USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ==========================================================================================
-- Procedure: [dbo].[COLCreateDIANInvoice]
-- Purpose:   Locks eligible active billable PatientTransactions for an insurer ClaimGuid or
--            self-pay account (ClaimGuid = 'Patient' scoped to @PatientVisit), reconciles
--            UBL 2.1 financial pillars, allocates the next DIAN sequence, generates a new
--            @RipsGuid internally, and atomically chains COLCreateRipsRecord.
--            Assumes pre-flight validation via COLValidateDianNumberingResolution.
--            Emits no SELECT result sets for OData datainsert compatibility.
-- Target:    SQL Server 2014+
-- ==========================================================================================

ALTER PROCEDURE [dbo].[COLCreateDIANInvoice]
    @InvoiceGuid  NVARCHAR(50),
    @FacilityId   NVARCHAR(50),
    @PatientVisit NVARCHAR(50),
    @ClaimGuid    NVARCHAR(50),
    @UserId       NVARCHAR(100) = N'DianBillingEngine'
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @InvoiceGuid  = LTRIM(RTRIM(@InvoiceGuid));
    SET @FacilityId   = LTRIM(RTRIM(@FacilityId));
    SET @PatientVisit = LTRIM(RTRIM(@PatientVisit));
    SET @ClaimGuid    = LTRIM(RTRIM(@ClaimGuid));
    SET @UserId       = ISNULL(NULLIF(LTRIM(RTRIM(@UserId)), N''), N'DianBillingEngine');

    DECLARE @IsSelfPay          BIT          = CASE WHEN UPPER(@ClaimGuid) = N'PATIENT' THEN 1 ELSE 0 END;
    DECLARE @EffectiveClaimGuid NVARCHAR(50) = CASE WHEN @IsSelfPay = 1 THEN N'Patient' ELSE @ClaimGuid END;
    DECLARE @RipsGuid           NVARCHAR(50) = CONVERT(NVARCHAR(50), NEWID());
    DECLARE @TranCount          INT          = @@TRANCOUNT;

    DECLARE @ColCharLen   INT = COLUMNPROPERTY(OBJECT_ID(N'ClinicalGeniusSupplyChain.[dbo].[DianInvoiceLines]'), N'ItemDescription', 'Precision');
    DECLARE @MaxDescChars INT = CASE
        WHEN @ColCharLen IS NULL THEN 500
        WHEN @ColCharLen = -1 OR @ColCharLen > 2350 THEN 2350
        ELSE @ColCharLen
    END;

    DECLARE @ResolutionGuid   NVARCHAR(50);
    DECLARE @InvoicePrefix    NVARCHAR(5);
    DECLARE @ResolutionNumber NVARCHAR(50);
    DECLARE @RangeFrom        BIGINT;
    DECLARE @RangeTo          BIGINT;
    DECLARE @LastUsedNumber   BIGINT;
    DECLARE @ExistingMaxSeq   BIGINT;
    DECLARE @NextSequence     BIGINT;
    DECLARE @InvoiceNumber    NVARCHAR(20);

    DECLARE @PatientId        NVARCHAR(50);
    DECLARE @PayerId          NVARCHAR(50);
    DECLARE @PayerCreditDays  INT;

    DECLARE @IssueDateTime DATETIMEOFFSET(7) = SWITCHOFFSET(SYSDATETIMEOFFSET(), '-05:00');
    DECLARE @DueDate       DATETIME;

    DECLARE @TotalClaimCopay     DECIMAL(18, 2) = 0.00;
    DECLARE @PriorInvoicedCopay  DECIMAL(18, 2) = 0.00;
    DECLARE @RemainingClaimCopay DECIMAL(18, 2) = 0.00;
    DECLARE @GrossAmount         DECIMAL(18, 2) = 0.00;
    DECLARE @DiscountAmount      DECIMAL(18, 2) = 0.00;
    DECLARE @TaxableAmount       DECIMAL(18, 2) = 0.00;
    DECLARE @TaxAmount           DECIMAL(18, 2) = 0.00;
    DECLARE @BillableBeforeCopay DECIMAL(18, 2) = 0.00;
    DECLARE @CopayOrCuotaAmount  DECIMAL(18, 2) = 0.00;
    DECLARE @NetAmount           DECIMAL(18, 2) = 0.00;

    DECLARE @LockedTransactions TABLE (
        TransactionGuid     NVARCHAR(50),
        TransactionType     NVARCHAR(50),
        CUMCode             NVARCHAR(50),
        CupsCode            NVARCHAR(50),
        ItemName            NVARCHAR(1800),
        ItemDescription     NVARCHAR(MAX),
        SurgicalComponent   NVARCHAR(500),
        TransactionQuantity DECIMAL(18, 4),
        TaxRate             DECIMAL(18, 8),
        NetAmount           DECIMAL(18, 4),
        DiscountAmount      DECIMAL(18, 4),
        TaxAmount           DECIMAL(18, 4),
        DateTimeEntered     DATETIME
    );

    DECLARE @CalculatedLines TABLE (
        LineNumber          INT,
        TransactionGuid     NVARCHAR(50),
        LineType            VARCHAR(30),
        ItemCode            NVARCHAR(50),
        ItemDescription     NVARCHAR(2350),
        Quantity            DECIMAL(18, 4),
        UnitOfMeasure       VARCHAR(5),
        UnitPrice           DECIMAL(18, 4),
        LineGrossAmount     DECIMAL(18, 2),
        LineDiscountAmount  DECIMAL(18, 2),
        LineTaxableAmount   DECIMAL(18, 2),
        LineTaxPercentage   DECIMAL(5, 2),
        LineTaxAmount       DECIMAL(18, 2),
        LineNetAmount       DECIMAL(18, 2)
    );

    BEGIN TRY
        IF @TranCount = 0
            BEGIN TRANSACTION;
        ELSE
            SAVE TRANSACTION sp_COLCreateDIANInvoice;

        -- 1. Resolve PatientId, Payer NIT (PayerId), Credit Days, and Copay/Coinsurance
        SELECT TOP (1)
            @PatientId = NULLIF(LTRIM(RTRIM(pvt.PatientId)), N'')
        FROM ClinicalGeniusEhr.[dbo].[PatientVisits] pvt
        WHERE pvt.PatientVisitUniqueId = @PatientVisit;

        IF @IsSelfPay = 1
        BEGIN
            SET @DueDate = CAST(@IssueDateTime AS DATETIME);
        END
        ELSE
        BEGIN
            SELECT TOP (1)
                @PayerId         = NULLIF(LTRIM(RTRIM(pyr.PayerId)), N''),
                @PayerCreditDays = pyr.PayerCreditDays,
                @TotalClaimCopay = ROUND(ISNULL(pyc.Copay, 0.00) + ISNULL(pyc.MedicalCoinsurance, 0.00), 2)
            FROM ClinicalGeniusSupplyChain.[dbo].[PayerClaims] pyc WITH (UPDLOCK, ROWLOCK)
            LEFT JOIN ClinicalGeniusEhr.[dbo].[PatientPayers] ppy
                ON ppy.PatientPayerGuid = pyc.PayerGuid
            LEFT JOIN ClinicalGeniusSupplyChain.[dbo].[InsurancePlans] isp
                ON isp.PlanGuid = ppy.PayerPlan
            LEFT JOIN ClinicalGeniusSupplyChain.[dbo].[InsuranceContracts] isc
                ON isc.ContractGuid = isp.ContractGuid
            LEFT JOIN ClinicalGeniusSupplyChain.[dbo].[Payers] pyr
                ON pyr.PayerGuid = COALESCE(isc.PayerGuid, isp.PayerGuid)
            WHERE pyc.ClaimGuid = @EffectiveClaimGuid
              AND pyc.FacilityId = @FacilityId;

            SET @DueDate = DATEADD(
                DAY,
                CASE WHEN ISNULL(@PayerCreditDays, 0) > 0 THEN @PayerCreditDays ELSE 30 END,
                CAST(@IssueDateTime AS DATETIME)
            );

            SELECT
                @PriorInvoicedCopay = ROUND(ISNULL(SUM(ISNULL(dii.CopayOrCuotaAmount, 0.00)), 0.00), 2)
            FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoices] dii WITH (UPDLOCK)
            WHERE dii.ClaimGuid = @EffectiveClaimGuid
              AND dii.FacilityId = @FacilityId
              AND dii.InvoiceType = '01'
              AND ISNULL(dii.DianStatus, N'') NOT IN (N'Cancelled', N'Voided', N'Rejected', N'Credited', N'Annulled');

            SET @RemainingClaimCopay = CASE
                WHEN @TotalClaimCopay > @PriorInvoicedCopay THEN ROUND(@TotalClaimCopay - @PriorInvoicedCopay, 2)
                ELSE 0.00
            END;
        END

        IF @PayerId IS NULL
        BEGIN
            SELECT TOP (1)
                @PayerId = NULLIF(LTRIM(RTRIM(pt.PtSSN)), N'')
            FROM ClinicalGeniusEhr.[dbo].[PatientTable] pt
            WHERE pt.RecordUniqueId = @PatientId;
        END

        SET @PayerId = ISNULL(@PayerId, N'222222222222');

        -- 2. Lock active sales invoice numbering resolution ('01') and allocate next sequence
        SELECT TOP (1)
            @ResolutionGuid   = dnr.ResolutionGuid,
            @InvoicePrefix    = UPPER(LTRIM(RTRIM(dnr.Prefix))),
            @ResolutionNumber = LTRIM(RTRIM(dnr.ResolutionNumber)),
            @RangeFrom        = dnr.RangeFrom,
            @RangeTo          = dnr.RangeTo,
            @LastUsedNumber   = dnr.LastUsedNumber
        FROM ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions] dnr WITH (UPDLOCK, ROWLOCK)
        WHERE dnr.FacilityId = @FacilityId
          AND dnr.DocumentType = '01'
          AND dnr.Active = 1
        ORDER BY
            dnr.IsDefault DESC,
            dnr.DateTimeEntered DESC;

        SELECT
            @ExistingMaxSeq = MAX(TRY_CAST(SUBSTRING(dii.InvoiceNumber, LEN(@InvoicePrefix) + 1, 20) AS BIGINT))
        FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoices] dii
        WHERE dii.FacilityId = @FacilityId
          AND (dii.InvoicePrefix = @InvoicePrefix OR dii.InvoicePrefix IS NULL)
          AND LEFT(dii.InvoiceNumber, LEN(@InvoicePrefix)) = @InvoicePrefix
          AND LEN(dii.InvoiceNumber) > LEN(@InvoicePrefix)
          AND SUBSTRING(dii.InvoiceNumber, LEN(@InvoicePrefix) + 1, 20) NOT LIKE N'%[^0-9]%'
          AND TRY_CAST(SUBSTRING(dii.InvoiceNumber, LEN(@InvoicePrefix) + 1, 20) AS BIGINT) BETWEEN @RangeFrom AND @RangeTo;

        SET @NextSequence = (
            CASE
                WHEN ISNULL(@ExistingMaxSeq, @RangeFrom - 1) > ISNULL(@LastUsedNumber, @RangeFrom - 1)
                    THEN @ExistingMaxSeq
                ELSE ISNULL(@LastUsedNumber, @RangeFrom - 1)
            END
        ) + 1;

        SET @InvoiceNumber = @InvoicePrefix + CAST(@NextSequence AS NVARCHAR(15));

        -- 3. Lock and stamp eligible unbatched active billable transactions scoped to @PatientVisit
        UPDATE ClinicalGeniusSupplyChain.[dbo].[PatientTransactions] WITH (UPDLOCK, ROWLOCK)
        SET
            ClaimGuid             = CASE WHEN @IsSelfPay = 1 THEN N'Patient' ELSE ClaimGuid END,
            DIANInvoiceBatchId    = @InvoiceGuid,
            CurrentWorkflowStatus = N'Batched for DIAN'
        OUTPUT
            INSERTED.TransactionGuid,
            INSERTED.TransactionType,
            INSERTED.CUMCode,
            INSERTED.CupsCode,
            INSERTED.ItemName,
            INSERTED.ItemDescription,
            INSERTED.SurgicalComponent,
            INSERTED.TransactionQuantity,
            INSERTED.TaxRate,
            INSERTED.NetAmount,
            INSERTED.DiscountAmount,
            INSERTED.TaxAmount,
            INSERTED.DateTimeEntered
        INTO @LockedTransactions
        WHERE Facility = @FacilityId
          AND PatientVisit = @PatientVisit
          AND (
              (@IsSelfPay = 0 AND ClaimGuid = @EffectiveClaimGuid)
              OR (
                  @IsSelfPay = 1
                  AND (
                      UPPER(LTRIM(RTRIM(ISNULL(ClaimGuid, N'')))) = N'PATIENT'
                      OR NULLIF(LTRIM(RTRIM(ClaimGuid)), N'') IS NULL
                  )
              )
          )
          AND Status = N'Active'
          AND ISNULL(NoBill, 0) = 0
          AND ISNULL(NetAmount, 0) > 0
          AND DIANInvoiceBatchId IS NULL
          AND (
              ISNULL(TransactionType, N'') <> N'Honorary'
              OR (TransactionType = N'Honorary' AND CurrentWorkflowStatus = N'Approved')
          );

        -- 4. Compute cent-exact UBL 2.1 line pillars with strict FEV-RIPS parity
        ;WITH NormalizedTx AS (
            SELECT
                ROW_NUMBER() OVER (ORDER BY pt.DateTimeEntered ASC) AS LineNumber,
                pt.TransactionGuid,
                CAST(LEFT(ISNULL(NULLIF(LTRIM(RTRIM(pt.TransactionType)), N''), N'Service'), 30) AS VARCHAR(30)) AS LineType,
                LEFT(
                    CASE
                        WHEN pt.TransactionType = N'Medication'
                            THEN COALESCE(NULLIF(LTRIM(RTRIM(pt.CUMCode)), N''), NULLIF(LTRIM(RTRIM(pt.CupsCode)), N''), N'000000')
                        ELSE COALESCE(NULLIF(LTRIM(RTRIM(pt.CupsCode)), N''), NULLIF(LTRIM(RTRIM(pt.CUMCode)), N''), N'000000')
                    END,
                    50
                ) AS ResolvedItemCode,
                COALESCE(
                    NULLIF(LTRIM(RTRIM(pt.ItemDescription)), N''),
                    NULLIF(LTRIM(RTRIM(pt.ItemName)), N'')
                ) AS BaseLabel,
                NULLIF(
                    RTRIM(LEFT(
                        LTRIM(RTRIM(ISNULL(pt.SurgicalComponent, N''))),
                        CASE WHEN @MaxDescChars >= 2303 THEN 500 ELSE (@MaxDescChars / 3) END
                    )),
                    N''
                ) AS CleanSurgicalComponent,
                ISNULL(pt.TransactionQuantity, 0.0000) AS Quantity,
                pt.TaxRate,
                ROUND(CASE WHEN ISNULL(pt.NetAmount, 0.00) > 0.00 THEN pt.NetAmount ELSE 0.00 END, 2) AS LineNetTarget,
                ROUND(CASE WHEN ISNULL(pt.DiscountAmount, 0.00) > 0.00 THEN pt.DiscountAmount ELSE 0.00 END, 2) AS CleanDiscount,
                ROUND(CASE WHEN ISNULL(pt.TaxAmount, 0.00) > 0.00 THEN pt.TaxAmount ELSE 0.00 END, 2) AS RawTax
            FROM @LockedTransactions pt
        ),
        BaseCalc AS (
            SELECT
                nt.LineNumber,
                nt.TransactionGuid,
                nt.LineType,
                nt.ResolvedItemCode AS ItemCode,
                CAST(
                    CASE
                        WHEN nt.BaseLabel IS NOT NULL
                             AND nt.CleanSurgicalComponent IS NOT NULL
                             AND CHARINDEX(nt.CleanSurgicalComponent, nt.BaseLabel) = 0
                        THEN LEFT(
                            nt.BaseLabel,
                            CASE
                                WHEN @MaxDescChars > LEN(nt.CleanSurgicalComponent) + 3
                                    THEN @MaxDescChars - 3 - LEN(nt.CleanSurgicalComponent)
                                ELSE 1
                            END
                        ) + N' - ' + nt.CleanSurgicalComponent
                        ELSE LEFT(
                            COALESCE(nt.BaseLabel, nt.CleanSurgicalComponent, nt.LineType + N' - ' + nt.ResolvedItemCode),
                            @MaxDescChars
                        )
                    END AS NVARCHAR(2350)
                ) AS ItemDescription,
                nt.Quantity,
                nt.TaxRate,
                nt.LineNetTarget,
                nt.CleanDiscount AS LineDiscountAmount,
                CASE
                    WHEN nt.RawTax <= nt.LineNetTarget THEN nt.RawTax
                    ELSE 0.00
                END AS LineTaxAmount,
                ROUND(
                    (nt.LineNetTarget - CASE WHEN nt.RawTax <= nt.LineNetTarget THEN nt.RawTax ELSE 0.00 END)
                    + nt.CleanDiscount,
                    2
                ) AS LineGrossAmount
            FROM NormalizedTx nt
        )
        INSERT INTO @CalculatedLines (
            LineNumber, TransactionGuid, LineType, ItemCode, ItemDescription,
            Quantity, UnitOfMeasure, UnitPrice, LineGrossAmount, LineDiscountAmount,
            LineTaxableAmount, LineTaxPercentage, LineTaxAmount, LineNetAmount
        )
        SELECT
            bc.LineNumber,
            bc.TransactionGuid,
            bc.LineType,
            bc.ItemCode,
            bc.ItemDescription,
            bc.Quantity,
            '94' AS UnitOfMeasure,
            CASE
                WHEN bc.Quantity > 0 THEN ROUND(bc.LineGrossAmount / bc.Quantity, 4)
                ELSE bc.LineGrossAmount
            END AS UnitPrice,
            bc.LineGrossAmount,
            bc.LineDiscountAmount,
            CASE
                WHEN bc.LineTaxAmount > 0.00 THEN ROUND(bc.LineGrossAmount - bc.LineDiscountAmount, 2)
                ELSE 0.00
            END AS LineTaxableAmount,
            CAST(
                CASE
                    WHEN bc.LineTaxAmount <= 0.00 THEN 0.00
                    WHEN ISNULL(bc.TaxRate, 0) > 0 AND bc.TaxRate <= 1 THEN ROUND(bc.TaxRate * 100.0, 2)
                    WHEN ISNULL(bc.TaxRate, 0) > 1 AND bc.TaxRate <= 100 THEN ROUND(bc.TaxRate, 2)
                    WHEN (bc.LineGrossAmount - bc.LineDiscountAmount) > 0.00
                         AND ((bc.LineTaxAmount / (bc.LineGrossAmount - bc.LineDiscountAmount)) * 100.0) <= 100.00
                        THEN ROUND((bc.LineTaxAmount / (bc.LineGrossAmount - bc.LineDiscountAmount)) * 100.0, 2)
                    ELSE 19.00
                END AS DECIMAL(5, 2)
            ) AS LineTaxPercentage,
            bc.LineTaxAmount,
            ROUND((bc.LineGrossAmount - bc.LineDiscountAmount) + bc.LineTaxAmount, 2) AS LineNetAmount
        FROM BaseCalc bc;

        -- 5. Aggregate header pillars and clamp copay to billable total
        SELECT
            @GrossAmount    = ISNULL(SUM(LineGrossAmount), 0.00),
            @DiscountAmount = ISNULL(SUM(LineDiscountAmount), 0.00),
            @TaxableAmount  = ISNULL(SUM(LineTaxableAmount), 0.00),
            @TaxAmount      = ISNULL(SUM(LineTaxAmount), 0.00)
        FROM @CalculatedLines;

        SET @BillableBeforeCopay = ROUND((@GrossAmount - @DiscountAmount) + @TaxAmount, 2);
        SET @CopayOrCuotaAmount  = CASE
            WHEN @RemainingClaimCopay > @BillableBeforeCopay THEN @BillableBeforeCopay
            ELSE @RemainingClaimCopay
        END;
        SET @NetAmount = ROUND(@BillableBeforeCopay - @CopayOrCuotaAmount, 2);

        -- 6. Commit consumed DIAN sequence on locked resolution
        UPDATE ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions]
        SET
            LastUsedNumber      = @NextSequence,
            DateTimeLastUpdated = GETDATE(),
            LastUpdatedBy       = @UserId
        WHERE ResolutionGuid = @ResolutionGuid;

        -- 7. Insert DIAN Invoice Header
        INSERT INTO ClinicalGeniusSupplyChain.[dbo].[DianInvoices] (
            FacilityId, InvoiceGuid, InvoicePrefix, InvoiceNumber, ResolutionNumber, PatientVisit,
            ClaimGuid, PatientId, PayerId, IssueDateTime, DueDate,
            OperationType, InvoiceType, GrossAmount, DiscountAmount, TaxableAmount,
            TaxAmount, CopayOrCuotaAmount, NetAmount, CUFE, CUDE, DianStatus,
            DateTimeEntered, LastUpdatedBy
        )
        VALUES (
            @FacilityId, @InvoiceGuid, @InvoicePrefix, @InvoiceNumber, @ResolutionNumber, @PatientVisit,
            @EffectiveClaimGuid, @PatientId, @PayerId, @IssueDateTime, @DueDate,
            '10', '01', @GrossAmount, @DiscountAmount, @TaxableAmount,
            @TaxAmount, @CopayOrCuotaAmount, @NetAmount, NULL, NULL, N'Draft',
            SYSDATETIME(), @UserId
        );

        -- 8. Insert DIAN Invoice Lines
        INSERT INTO ClinicalGeniusSupplyChain.[dbo].[DianInvoiceLines] (
            FacilityId, InvoiceGuid, LineNumber, TransactionGuid, LineType,
            ItemCode, ItemDescription, Quantity, UnitOfMeasure,
            UnitPrice, LineGrossAmount, LineDiscountAmount, LineTaxableAmount,
            LineTaxPercentage, LineTaxAmount, LineNetAmount
        )
        SELECT
            @FacilityId,
            @InvoiceGuid,
            cl.LineNumber,
            cl.TransactionGuid,
            cl.LineType,
            cl.ItemCode,
            cl.ItemDescription,
            cl.Quantity,
            cl.UnitOfMeasure,
            cl.UnitPrice,
            cl.LineGrossAmount,
            cl.LineDiscountAmount,
            cl.LineTaxableAmount,
            cl.LineTaxPercentage,
            cl.LineTaxAmount,
            cl.LineNetAmount
        FROM @CalculatedLines cl;

        -- 9. Atomically generate paired MinSalud FEV-RIPS record
        EXEC ClinicalGeniusSupplyChain.[dbo].[COLCreateRipsRecord]
            @RipsGuid    = @RipsGuid,
            @InvoiceGuid = @InvoiceGuid,
            @FacilityId  = @FacilityId;

        IF @TranCount = 0
            COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @TranCount = 0 AND XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        ELSE IF @TranCount > 0 AND XACT_STATE() = 1
            ROLLBACK TRANSACTION sp_COLCreateDIANInvoice;

        THROW;
    END CATCH;
END;
GO