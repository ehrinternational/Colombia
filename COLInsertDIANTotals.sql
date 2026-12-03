USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'[odata].[COLInsertDIANTotals]', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE [odata].[COLInsertDIANTotals] AS RETURN 0;');
GO

-- ==========================================================================================
-- Procedure: [dbo].[COLInsertDIANTotals]
-- Purpose:   Normalizes batch-inserted DianInvoiceLines for an InvoiceGuid, aggregates all
--            DIAN UBL 2.1 financial pillars onto DianInvoices, reconciles Credit Note ('91')
--            copay offsets, and updates source invoice/transaction state on annulment.
--            Assumes pre-flight validation in the UI prior to execution.
--            Emits no SELECT result sets for OData datainsert compatibility.
-- Target:    SQL Server 2014+
-- ==========================================================================================

ALTER PROCEDURE [odata].[COLInsertDIANTotals]
    @InvoiceGuid NVARCHAR(50)=NULL,
    @UserId      NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @InvoiceGuid = LTRIM(RTRIM(@InvoiceGuid));
    SET @UserId      = NULLIF(LTRIM(RTRIM(@UserId)), N'');

    DECLARE @TranCount INT = @@TRANCOUNT;

    DECLARE @FacilityId        NVARCHAR(50);
    DECLARE @InvoiceType       VARCHAR(5);
    DECLARE @SourceInvoiceGuid NVARCHAR(50);
    DECLARE @ReasonCode        INT;
    DECLARE @CurrentCopay      DECIMAL(18, 2) = 0.00;
    DECLARE @EffectiveCopay    DECIMAL(18, 2) = 0.00;
    DECLARE @EffectiveUserId   NVARCHAR(100);

    DECLARE @GrossAmount       DECIMAL(18, 2) = 0.00;
    DECLARE @DiscountAmount    DECIMAL(18, 2) = 0.00;
    DECLARE @TaxableAmount     DECIMAL(18, 2) = 0.00;
    DECLARE @TaxAmount         DECIMAL(18, 2) = 0.00;
    DECLARE @LinesNetTotal     DECIMAL(18, 2) = 0.00;
    DECLARE @NetAmount         DECIMAL(18, 2) = 0.00;

    DECLARE @OrigGrossAmount        DECIMAL(18, 2) = 0.00;
    DECLARE @OrigDiscountAmount     DECIMAL(18, 2) = 0.00;
    DECLARE @OrigTaxAmount          DECIMAL(18, 2) = 0.00;
    DECLARE @OrigCopayAmount        DECIMAL(18, 2) = 0.00;
    DECLARE @OrigNetAmount          DECIMAL(18, 2) = 0.00;
    DECLARE @OrigLinesTotal         DECIMAL(18, 2) = 0.00;
    DECLARE @ExistingCreditedLines  DECIMAL(18, 2) = 0.00;
    DECLARE @ExistingCreditedCopay  DECIMAL(18, 2) = 0.00;
    DECLARE @ExistingCreditedNet    DECIMAL(18, 2) = 0.00;
    DECLARE @RemainingCreditableNet DECIMAL(18, 2) = 0.00;
    DECLARE @RemainingCopayOffset   DECIMAL(18, 2) = 0.00;

    DECLARE @NormalizedLines TABLE (
        InvoiceLineGuid    NVARCHAR(50) PRIMARY KEY,
        FacilityId         NVARCHAR(50),
        NewLineNumber      INT,
        LineType           VARCHAR(30),
        Quantity           DECIMAL(18, 4),
        UnitOfMeasure      VARCHAR(5),
        UnitPrice          DECIMAL(18, 4),
        LineGrossAmount    DECIMAL(18, 2),
        LineDiscountAmount DECIMAL(18, 2),
        LineTaxableAmount  DECIMAL(18, 2),
        LineTaxPercentage  DECIMAL(5, 2),
        LineTaxAmount      DECIMAL(18, 2),
        LineNetAmount      DECIMAL(18, 2)
    );

    BEGIN TRY
        IF @TranCount = 0
            BEGIN TRANSACTION;
        ELSE
            SAVE TRANSACTION sp_COLInsertDIANTotals;

        -- 1. Lock and read target DianInvoices header
        SELECT TOP (1)
            @FacilityId        = NULLIF(LTRIM(RTRIM(dii.FacilityId)), N''),
            @InvoiceType       = LTRIM(RTRIM(dii.InvoiceType)),
            @SourceInvoiceGuid = NULLIF(LTRIM(RTRIM(dii.SourceInvoiceGuid)), N''),
            @ReasonCode        = dii.ReasonCode,
            @CurrentCopay      = ROUND(ISNULL(dii.CopayOrCuotaAmount, 0.00), 2),
            @EffectiveUserId   = COALESCE(@UserId, NULLIF(LTRIM(RTRIM(dii.LastUpdatedBy)), N''), N'DianBillingEngine')
        FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoices] dii WITH (UPDLOCK, ROWLOCK)
        WHERE dii.InvoiceGuid = @InvoiceGuid;

        -- 2. Normalize batch-inserted DianInvoiceLines for UBL 2.1 line parity
        ;WITH RawLines AS (
            SELECT
                dil.InvoiceLineGuid,
                COALESCE(NULLIF(LTRIM(RTRIM(dil.FacilityId)), N''), @FacilityId) AS FacilityId,
                ROW_NUMBER() OVER (
                    ORDER BY CASE WHEN ISNULL(dil.LineNumber, 0) > 0 THEN dil.LineNumber ELSE 2147483647 END ASC
                ) AS NewLineNumber,
                LEFT(
                    COALESCE(
                        NULLIF(LTRIM(RTRIM(dil.LineType)), ''),
                        CASE
                            WHEN @InvoiceType = '91' THEN 'CreditNote'
                            WHEN @InvoiceType = '92' THEN 'DebitNote'
                            ELSE 'Service'
                        END
                    ),
                    30
                ) AS ResolvedLineType,
                LEFT(COALESCE(NULLIF(LTRIM(RTRIM(dil.UnitOfMeasure)), ''), '94'), 5) AS ResolvedUOM,
                CASE
                    WHEN ISNULL(dil.Quantity, 0.0000) > 0.0000 THEN dil.Quantity
                    ELSE 1.0000
                END AS EffectiveQty,
                ROUND(CASE WHEN ISNULL(dil.UnitPrice, 0.00) > 0.00 THEN dil.UnitPrice ELSE 0.00 END, 4) AS RawUnitPrice,
                ROUND(CASE WHEN ISNULL(dil.LineGrossAmount, 0.00) > 0.00 THEN dil.LineGrossAmount ELSE 0.00 END, 2) AS RawGross,
                ROUND(CASE WHEN ISNULL(dil.LineDiscountAmount, 0.00) > 0.00 THEN dil.LineDiscountAmount ELSE 0.00 END, 2) AS RawDiscount,
                ROUND(CASE WHEN ISNULL(dil.LineTaxPercentage, 0.00) > 0.00 THEN dil.LineTaxPercentage ELSE 0.00 END, 2) AS RawTaxPct,
                ROUND(CASE WHEN ISNULL(dil.LineTaxAmount, 0.00) > 0.00 THEN dil.LineTaxAmount ELSE 0.00 END, 2) AS RawTaxAmt,
                ROUND(CASE WHEN ISNULL(dil.LineNetAmount, 0.00) > 0.00 THEN dil.LineNetAmount ELSE 0.00 END, 2) AS RawNet
            FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoiceLines] dil WITH (UPDLOCK, ROWLOCK)
            WHERE dil.InvoiceGuid = @InvoiceGuid
        ),
        GrossResolved AS (
            SELECT
                rl.*,
                CASE
                    WHEN rl.RawGross > 0.00 THEN rl.RawGross
                    WHEN rl.RawUnitPrice > 0.00 THEN ROUND(rl.EffectiveQty * rl.RawUnitPrice, 2)
                    WHEN rl.RawNet > 0.00 THEN ROUND(
                        (rl.RawNet - CASE WHEN rl.RawTaxAmt <= rl.RawNet THEN rl.RawTaxAmt ELSE 0.00 END) + rl.RawDiscount,
                        2
                    )
                    ELSE 0.00
                END AS ResolvedGross
            FROM RawLines rl
        ),
        PillarResolved AS (
            SELECT
                gr.InvoiceLineGuid,
                gr.FacilityId,
                gr.NewLineNumber,
                gr.ResolvedLineType,
                gr.EffectiveQty,
                gr.ResolvedUOM,
                CASE
                    WHEN gr.RawUnitPrice > 0.00 THEN gr.RawUnitPrice
                    ELSE ROUND(gr.ResolvedGross / gr.EffectiveQty, 4)
                END AS ResolvedUnitPrice,
                gr.ResolvedGross,
                d.ResolvedDiscount,
                gr.RawTaxPct,
                CASE
                    WHEN gr.RawTaxAmt > 0.00 THEN gr.RawTaxAmt
                    WHEN gr.RawTaxPct > 0.00 AND (gr.ResolvedGross - d.ResolvedDiscount) > 0.00
                    THEN ROUND(
                        (gr.ResolvedGross - d.ResolvedDiscount)
                        * (CASE WHEN gr.RawTaxPct <= 1.00 THEN gr.RawTaxPct ELSE (gr.RawTaxPct / 100.0) END),
                        2
                    )
                    ELSE 0.00
                END AS ResolvedTaxAmt
            FROM GrossResolved gr
            CROSS APPLY (
                SELECT CASE
                    WHEN gr.RawDiscount > gr.ResolvedGross THEN gr.ResolvedGross
                    ELSE gr.RawDiscount
                END AS ResolvedDiscount
            ) d
        )
        INSERT INTO @NormalizedLines (
            InvoiceLineGuid, FacilityId, NewLineNumber, LineType, Quantity, UnitOfMeasure,
            UnitPrice, LineGrossAmount, LineDiscountAmount, LineTaxableAmount,
            LineTaxPercentage, LineTaxAmount, LineNetAmount
        )
        SELECT
            pr.InvoiceLineGuid,
            pr.FacilityId,
            pr.NewLineNumber,
            pr.ResolvedLineType,
            pr.EffectiveQty,
            pr.ResolvedUOM,
            pr.ResolvedUnitPrice,
            pr.ResolvedGross,
            pr.ResolvedDiscount,
            CASE
                WHEN pr.ResolvedTaxAmt > 0.00 THEN ROUND(pr.ResolvedGross - pr.ResolvedDiscount, 2)
                ELSE 0.00
            END AS LineTaxableAmount,
            CAST(
                CASE
                    WHEN pr.ResolvedTaxAmt <= 0.00 THEN 0.00
                    WHEN pr.RawTaxPct > 0.00 AND pr.RawTaxPct <= 1.00 THEN ROUND(pr.RawTaxPct * 100.0, 2)
                    WHEN pr.RawTaxPct > 1.00 AND pr.RawTaxPct <= 100.00 THEN ROUND(pr.RawTaxPct, 2)
                    WHEN (pr.ResolvedGross - pr.ResolvedDiscount) > 0.00
                         AND ((pr.ResolvedTaxAmt / (pr.ResolvedGross - pr.ResolvedDiscount)) * 100.0) <= 100.00
                        THEN ROUND((pr.ResolvedTaxAmt / (pr.ResolvedGross - pr.ResolvedDiscount)) * 100.0, 2)
                    ELSE 19.00
                END AS DECIMAL(5, 2)
            ) AS LineTaxPercentage,
            pr.ResolvedTaxAmt,
            ROUND((pr.ResolvedGross - pr.ResolvedDiscount) + pr.ResolvedTaxAmt, 2) AS LineNetAmount
        FROM PillarResolved pr;

        UPDATE dil
        SET
            dil.FacilityId         = nl.FacilityId,
            dil.LineNumber         = nl.NewLineNumber,
            dil.LineType           = nl.LineType,
            dil.Quantity           = nl.Quantity,
            dil.UnitOfMeasure      = nl.UnitOfMeasure,
            dil.UnitPrice          = nl.UnitPrice,
            dil.LineGrossAmount    = nl.LineGrossAmount,
            dil.LineDiscountAmount = nl.LineDiscountAmount,
            dil.LineTaxableAmount  = nl.LineTaxableAmount,
            dil.LineTaxPercentage  = nl.LineTaxPercentage,
            dil.LineTaxAmount      = nl.LineTaxAmount,
            dil.LineNetAmount      = nl.LineNetAmount
        FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoiceLines] dil
        INNER JOIN @NormalizedLines nl
            ON nl.InvoiceLineGuid = dil.InvoiceLineGuid
        WHERE dil.InvoiceGuid = @InvoiceGuid;

        -- 3. Aggregate header pillars from normalized lines
        SELECT
            @GrossAmount    = ISNULL(SUM(LineGrossAmount), 0.00),
            @DiscountAmount = ISNULL(SUM(LineDiscountAmount), 0.00),
            @TaxableAmount  = ISNULL(SUM(LineTaxableAmount), 0.00),
            @TaxAmount      = ISNULL(SUM(LineTaxAmount), 0.00)
        FROM @NormalizedLines;

        SET @LinesNetTotal  = ROUND((@GrossAmount - @DiscountAmount) + @TaxAmount, 2);
        SET @EffectiveCopay = @CurrentCopay;

        -- 4. Reconcile Credit Note ('91') copay offset against source invoice
        IF @InvoiceType = '91'
        BEGIN
            SELECT TOP (1)
                @OrigGrossAmount    = ISNULL(GrossAmount, 0.00),
                @OrigDiscountAmount = ISNULL(DiscountAmount, 0.00),
                @OrigTaxAmount      = ISNULL(TaxAmount, 0.00),
                @OrigCopayAmount    = ISNULL(CopayOrCuotaAmount, 0.00),
                @OrigNetAmount      = ISNULL(NetAmount, 0.00)
            FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoices] WITH (UPDLOCK, ROWLOCK)
            WHERE InvoiceGuid = @SourceInvoiceGuid
              AND FacilityId = @FacilityId;

            SET @OrigLinesTotal = ROUND((@OrigGrossAmount - @OrigDiscountAmount) + @OrigTaxAmount, 2);

            SELECT
                @ExistingCreditedLines = ROUND(ISNULL(SUM(ISNULL(GrossAmount, 0.00) - ISNULL(DiscountAmount, 0.00) + ISNULL(TaxAmount, 0.00)), 0.00), 2),
                @ExistingCreditedCopay = ROUND(ISNULL(SUM(ISNULL(CopayOrCuotaAmount, 0.00)), 0.00), 2),
                @ExistingCreditedNet   = ROUND(ISNULL(SUM(ISNULL(NetAmount, 0.00)), 0.00), 2)
            FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoices] WITH (UPDLOCK)
            WHERE SourceInvoiceGuid = @SourceInvoiceGuid
              AND FacilityId = @FacilityId
              AND InvoiceType = '91'
              AND InvoiceGuid <> @InvoiceGuid
              AND ISNULL(LTRIM(RTRIM(DianStatus)), N'') NOT IN (N'Cancelled', N'Voided', N'Rejected', N'Annulled');

            SET @RemainingCreditableNet = CASE
                WHEN @OrigNetAmount > @ExistingCreditedNet THEN ROUND(@OrigNetAmount - @ExistingCreditedNet, 2)
                ELSE 0.00
            END;

            SET @RemainingCopayOffset = CASE
                WHEN @OrigCopayAmount > @ExistingCreditedCopay THEN ROUND(@OrigCopayAmount - @ExistingCreditedCopay, 2)
                ELSE 0.00
            END;

            IF @EffectiveCopay = 0.00
               AND @RemainingCopayOffset > 0.00
               AND @LinesNetTotal > @RemainingCreditableNet
            BEGIN
                SET @EffectiveCopay = CASE
                    WHEN ROUND(@LinesNetTotal - @RemainingCreditableNet, 2) > @RemainingCopayOffset
                        THEN @RemainingCopayOffset
                    ELSE ROUND(@LinesNetTotal - @RemainingCreditableNet, 2)
                END;
            END
        END

        IF @EffectiveCopay > @LinesNetTotal
            SET @EffectiveCopay = @LinesNetTotal;

        SET @NetAmount = ROUND(@LinesNetTotal - @EffectiveCopay, 2);

        -- 5. Update DianInvoices header totals
        UPDATE ClinicalGeniusSupplyChain.[dbo].[DianInvoices]
        SET
            GrossAmount         = @GrossAmount,
            DiscountAmount      = @DiscountAmount,
            TaxableAmount       = @TaxableAmount,
            TaxAmount           = @TaxAmount,
            CopayOrCuotaAmount  = @EffectiveCopay,
            NetAmount           = @NetAmount,
            DateTimeLastUpdated = GETDATE(),
            LastUpdatedBy       = @EffectiveUserId
        WHERE InvoiceGuid = @InvoiceGuid;

        -- 6. Update source invoice and unlock transactions on annulment (ReasonCode = 2) or full credit
        IF @InvoiceType = '91'
           AND (
               @ReasonCode = 2
               OR (@OrigLinesTotal > 0.00 AND (@ExistingCreditedLines + @LinesNetTotal) >= @OrigLinesTotal)
               OR (@OrigNetAmount > 0.00 AND (@ExistingCreditedNet + @NetAmount) >= @OrigNetAmount)
           )
        BEGIN
            UPDATE ClinicalGeniusSupplyChain.[dbo].[DianInvoices]
            SET
                DianStatus          = CASE WHEN @ReasonCode = 2 THEN N'Annulled' ELSE N'Credited' END,
                DateTimeLastUpdated = GETDATE(),
                LastUpdatedBy       = @EffectiveUserId
            WHERE InvoiceGuid = @SourceInvoiceGuid
              AND FacilityId = @FacilityId;

            IF @ReasonCode = 2
            BEGIN
                UPDATE ClinicalGeniusSupplyChain.[dbo].[PatientTransactions] WITH (UPDLOCK, ROWLOCK)
                SET
                    DIANInvoiceBatchId    = NULL,
                    RIPSBatchId           = NULL,
                    CurrentWorkflowStatus = CASE
                        WHEN TransactionType = N'Honorary' THEN N'Approved'
                        ELSE N'Ready for DIAN'
                    END
                WHERE DIANInvoiceBatchId = @SourceInvoiceGuid
                  AND Facility = @FacilityId;
            END
        END

        IF @TranCount = 0
            COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @TranCount = 0 AND XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        ELSE IF @TranCount > 0 AND XACT_STATE() = 1
            ROLLBACK TRANSACTION sp_COLInsertDIANTotals;

        THROW;
    END CATCH;
END;
GO
