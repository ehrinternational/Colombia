USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ==========================================================================================
-- Procedure: [dbo].[COLValidateDianNumberingResolution]
-- Purpose:   Single-call OData pre-flight validation prior to COLCreateDIANInvoice ('01',
--            requiring PatientVisit + ClaimGuid where ClaimGuid = 'Patient' is self-pay) or
--            COLCreateDianAdjustmentNote ('91'/'92', requiring SourceInvoiceGuid and
--            hydrating FacilityId from the source sales invoice when omitted by the UI).
--            Returns strictly ValidationStatus ('Valid' or 'NotValid').
-- Target:    SQL Server 2014+
-- ==========================================================================================

ALTER PROCEDURE [dbo].[COLValidateDianNumberingResolution]
    @FacilityId        NVARCHAR(50) = NULL,
    @DocumentType      VARCHAR(5)   = '01',
    @SourceInvoiceGuid NVARCHAR(50) = NULL,
    @ClaimGuid         NVARCHAR(50) = NULL,
    @PatientVisit      NVARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SET @FacilityId        = NULLIF(LTRIM(RTRIM(@FacilityId)), N'');
    SET @DocumentType      = ISNULL(NULLIF(LTRIM(RTRIM(@DocumentType)), ''), '01');
    SET @SourceInvoiceGuid = NULLIF(LTRIM(RTRIM(@SourceInvoiceGuid)), N'');
    SET @ClaimGuid         = NULLIF(LTRIM(RTRIM(@ClaimGuid)), N'');
    SET @PatientVisit      = NULLIF(LTRIM(RTRIM(@PatientVisit)), N'');

    DECLARE @ValidationStatus  NVARCHAR(10) = N'NotValid';
    DECLARE @SafetyBuffer      INT          = 20;
    DECLARE @EffectiveBuffer   INT          = 20;
    DECLARE @PrerequisitesOk   BIT          = 1;
    DECLARE @IsSelfPay         BIT          = CASE WHEN UPPER(@ClaimGuid) = N'PATIENT' THEN 1 ELSE 0 END;

    DECLARE @SourceFound       BIT          = 0;
    DECLARE @VisitPatientId    NVARCHAR(50);
    DECLARE @ResolvedPayerType VARCHAR(5)   = '01';
    DECLARE @HasEligibleTx     BIT          = 0;

    DECLARE @ResolutionGuid    NVARCHAR(50);
    DECLARE @Prefix            NVARCHAR(5);
    DECLARE @ResolutionNumber  NVARCHAR(50);
    DECLARE @RangeFrom         BIGINT;
    DECLARE @RangeTo           BIGINT;
    DECLARE @LastUsedNumber    BIGINT;
    DECLARE @ValidFrom         DATE;
    DECLARE @ValidTo           DATE;
    DECLARE @ExistingMaxSeq    BIGINT;
    DECLARE @EffectiveLastUsed BIGINT;
    DECLARE @RemainingNumbers  BIGINT       = 0;

    DECLARE @IssueDateTime     DATETIMEOFFSET(7) = SWITCHOFFSET(SYSDATETIMEOFFSET(), '-05:00');
    DECLARE @IssueDate         DATE              = CAST(@IssueDateTime AS DATE);
    DECLARE @BufferedIssueDate DATE              = CAST(DATEADD(MINUTE, 15, @IssueDateTime) AS DATE);

    -- 1. Credit ('91') and Debit ('92') Notes: validate active '01' source invoice and hydrate @FacilityId
    IF @DocumentType IN ('91', '92')
    BEGIN
        IF @SourceInvoiceGuid IS NOT NULL
        BEGIN
            SELECT TOP (1)
                @SourceFound = 1,
                @FacilityId  = COALESCE(@FacilityId, NULLIF(LTRIM(RTRIM(dii.FacilityId)), N''))
            FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoices] dii WITH (NOLOCK)
            WHERE dii.InvoiceGuid = @SourceInvoiceGuid
              AND (@FacilityId IS NULL OR dii.FacilityId = @FacilityId)
              AND LTRIM(RTRIM(dii.InvoiceType)) = '01'
              AND NULLIF(LTRIM(RTRIM(dii.FacilityId)), N'') IS NOT NULL
              AND NULLIF(LTRIM(RTRIM(dii.PatientVisit)), N'') IS NOT NULL
              AND NULLIF(LTRIM(RTRIM(dii.ClaimGuid)), N'') IS NOT NULL
              AND NULLIF(LTRIM(RTRIM(dii.PatientId)), N'') IS NOT NULL
              AND ISNULL(LTRIM(RTRIM(dii.DianStatus)), N'') NOT IN (N'Cancelled', N'Voided', N'Rejected', N'Credited', N'Annulled');
        END

        IF @SourceFound = 0 OR @FacilityId IS NULL
        BEGIN
            SET @PrerequisitesOk = 0;
        END
    END
    -- 2. Sales Invoice ('01'): both @PatientVisit and @ClaimGuid ('Patient' or PayerClaims GUID) are required
    ELSE IF @DocumentType = '01'
    BEGIN
        IF @PatientVisit IS NULL OR @ClaimGuid IS NULL
        BEGIN
            SET @PrerequisitesOk = 0;
        END
        ELSE IF @IsSelfPay = 1
        BEGIN
            SET @ResolvedPayerType = '12'; -- Particular (MinSalud RIPS TipoUsuario)

            SELECT TOP (1)
                @HasEligibleTx = 1,
                @FacilityId    = COALESCE(@FacilityId, NULLIF(LTRIM(RTRIM(ptx.Facility)), N''))
            FROM ClinicalGeniusSupplyChain.[dbo].[PatientTransactions] ptx WITH (NOLOCK)
            WHERE ptx.PatientVisit = @PatientVisit
              AND (@FacilityId IS NULL OR ptx.Facility = @FacilityId)
              AND (
                  UPPER(LTRIM(RTRIM(ISNULL(ptx.ClaimGuid, N'')))) = N'PATIENT'
                  OR NULLIF(LTRIM(RTRIM(ptx.ClaimGuid)), N'') IS NULL
              )
              AND ptx.Status = N'Active'
              AND ISNULL(ptx.NoBill, 0) = 0
              AND ISNULL(ptx.NetAmount, 0) > 0
              AND ptx.DIANInvoiceBatchId IS NULL
              AND (
                  ISNULL(ptx.TransactionType, N'') <> N'Honorary'
                  OR (ptx.TransactionType = N'Honorary' AND ptx.CurrentWorkflowStatus = N'Approved')
              );
        END
        ELSE
        BEGIN
            SELECT TOP (1)
                @HasEligibleTx     = 1,
                @FacilityId        = COALESCE(@FacilityId, NULLIF(LTRIM(RTRIM(pyc.FacilityId)), N'')),
                @ResolvedPayerType = CAST(LEFT(COALESCE(NULLIF(LTRIM(RTRIM(pyr.PayerType)), ''), '01'), 5) AS VARCHAR(5))
            FROM ClinicalGeniusSupplyChain.[dbo].[PayerClaims] pyc WITH (NOLOCK)
            LEFT JOIN ClinicalGeniusEhr.[dbo].[PatientPayers] ppy WITH (NOLOCK)
                ON ppy.PatientPayerGuid = pyc.PayerGuid
            LEFT JOIN ClinicalGeniusSupplyChain.[dbo].[InsurancePlans] isp WITH (NOLOCK)
                ON isp.PlanGuid = ppy.PayerPlan
            LEFT JOIN ClinicalGeniusSupplyChain.[dbo].[InsuranceContracts] isc WITH (NOLOCK)
                ON isc.ContractGuid = isp.ContractGuid
            LEFT JOIN ClinicalGeniusSupplyChain.[dbo].[Payers] pyr WITH (NOLOCK)
                ON pyr.PayerGuid = COALESCE(isc.PayerGuid, isp.PayerGuid)
            WHERE pyc.ClaimGuid = @ClaimGuid
              AND (pyc.PatientVisit IS NULL OR pyc.PatientVisit = @PatientVisit)
              AND (@FacilityId IS NULL OR pyc.FacilityId = @FacilityId)
              AND EXISTS (
                  SELECT 1
                  FROM ClinicalGeniusSupplyChain.[dbo].[PatientTransactions] ptx WITH (NOLOCK)
                  WHERE ptx.ClaimGuid = pyc.ClaimGuid
                    AND ptx.PatientVisit = @PatientVisit
                    AND ptx.Facility = COALESCE(@FacilityId, pyc.FacilityId)
                    AND ptx.Status = N'Active'
                    AND ISNULL(ptx.NoBill, 0) = 0
                    AND ISNULL(ptx.NetAmount, 0) > 0
                    AND ptx.DIANInvoiceBatchId IS NULL
                    AND (
                        ISNULL(ptx.TransactionType, N'') <> N'Honorary'
                        OR (ptx.TransactionType = N'Honorary' AND ptx.CurrentWorkflowStatus = N'Approved')
                    )
              );
        END

        IF @PrerequisitesOk = 1
        BEGIN
            IF @HasEligibleTx = 0 OR @FacilityId IS NULL
            BEGIN
                SET @PrerequisitesOk = 0;
            END
            ELSE
            BEGIN
                SELECT TOP (1)
                    @VisitPatientId = NULLIF(LTRIM(RTRIM(pv.PatientId)), N'')
                FROM ClinicalGeniusEhr.[dbo].[PatientVisits] pv WITH (NOLOCK)
                WHERE pv.PatientVisitUniqueId = @PatientVisit;

                -- Verify Visit + PatientTable demographics exist via RecordUniqueId GUID
                IF @VisitPatientId IS NULL
                   OR NOT EXISTS (
                       SELECT 1
                       FROM ClinicalGeniusEhr.[dbo].[PatientTable] pt WITH (NOLOCK)
                       WHERE pt.RecordUniqueId = @VisitPatientId
                   )
                BEGIN
                    SET @PrerequisitesOk = 0;
                END

                -- Verify mandatory SOAT Fasecolda RegistroSIRAS only for insurer SOAT claims (TipoUsuario = '10')
                IF @PrerequisitesOk = 1
                   AND @IsSelfPay = 0
                   AND @ResolvedPayerType = '10'
                   AND NOT EXISTS (
                       SELECT 1
                       FROM ClinicalGeniusSupplyChain.[dbo].[Accident] acc WITH (NOLOCK)
                       WHERE acc.PatientVisit = @PatientVisit
                         AND NULLIF(LTRIM(RTRIM(acc.RegistroSIRAS)), N'') IS NOT NULL
                   )
                BEGIN
                    SET @PrerequisitesOk = 0;
                END
            END
        END
    END
    ELSE
    BEGIN
        SET @PrerequisitesOk = 0;
    END

    -- 3. Validate active DianNumberingResolutions entry, ResolutionNumber, date window, and buffered capacity
    IF @PrerequisitesOk = 1 AND @FacilityId IS NOT NULL
    BEGIN
        SELECT TOP (1)
            @ResolutionGuid   = dnr.ResolutionGuid,
            @Prefix           = NULLIF(UPPER(LTRIM(RTRIM(dnr.Prefix))), N''),
            @ResolutionNumber = NULLIF(LTRIM(RTRIM(dnr.ResolutionNumber)), N''),
            @RangeFrom        = dnr.RangeFrom,
            @RangeTo          = dnr.RangeTo,
            @LastUsedNumber   = dnr.LastUsedNumber,
            @ValidFrom        = dnr.ValidFrom,
            @ValidTo          = dnr.ValidTo
        FROM ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions] dnr WITH (NOLOCK)
        WHERE dnr.FacilityId = @FacilityId
          AND dnr.DocumentType = @DocumentType
          AND dnr.Active = 1
        ORDER BY
            dnr.IsDefault DESC,
            dnr.DateTimeEntered DESC;

        IF @ResolutionGuid IS NOT NULL
           AND @Prefix IS NOT NULL
           AND @ResolutionNumber IS NOT NULL
           AND @RangeFrom >= 1
           AND @RangeTo >= @RangeFrom
           AND (
               @DocumentType NOT IN ('01', '02', '03', '04')
               OR (@ValidFrom IS NOT NULL AND @ValidTo IS NOT NULL)
           )
           AND (@ValidFrom IS NULL OR @IssueDate >= @ValidFrom)
           AND (@ValidTo IS NULL OR (@IssueDate <= @ValidTo AND @BufferedIssueDate <= @ValidTo))
        BEGIN
            SELECT
                @ExistingMaxSeq = MAX(TRY_CAST(SUBSTRING(dii.InvoiceNumber, LEN(@Prefix) + 1, 20) AS BIGINT))
            FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoices] dii WITH (NOLOCK)
            WHERE dii.FacilityId = @FacilityId
              AND (dii.InvoicePrefix = @Prefix OR dii.InvoicePrefix IS NULL)
              AND LEFT(dii.InvoiceNumber, LEN(@Prefix)) = @Prefix
              AND LEN(dii.InvoiceNumber) > LEN(@Prefix)
              AND SUBSTRING(dii.InvoiceNumber, LEN(@Prefix) + 1, 20) NOT LIKE N'%[^0-9]%'
              AND TRY_CAST(SUBSTRING(dii.InvoiceNumber, LEN(@Prefix) + 1, 20) AS BIGINT) BETWEEN @RangeFrom AND @RangeTo;

            SET @EffectiveLastUsed = CASE
                WHEN ISNULL(@ExistingMaxSeq, @RangeFrom - 1) > ISNULL(@LastUsedNumber, @RangeFrom - 1)
                    THEN @ExistingMaxSeq
                ELSE ISNULL(@LastUsedNumber, @RangeFrom - 1)
            END;

            IF @EffectiveLastUsed < (@RangeFrom - 1)
                SET @EffectiveLastUsed = @RangeFrom - 1;

            SET @RemainingNumbers = CASE
                WHEN @RangeTo > @EffectiveLastUsed THEN (@RangeTo - @EffectiveLastUsed)
                ELSE 0
            END;

            SET @EffectiveBuffer = CASE
                WHEN (@RangeTo - @RangeFrom) < @SafetyBuffer THEN
                    CASE WHEN (@RangeTo - @RangeFrom) >= 1 THEN 1 ELSE 0 END
                ELSE @SafetyBuffer
            END;

            IF @RemainingNumbers > @EffectiveBuffer
                SET @ValidationStatus = N'Valid';
        END
    END

    SELECT @ValidationStatus AS ValidationStatus;
END;
GO