USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ==========================================================================================
-- Procedure: [dbo].[COLGetDIANInvoices]
-- Purpose:   Retrieves DIAN electronic invoices ('01'), credit notes ('91'), and debit notes
--            ('92') under multi-tenant isolation with Colombia (-05:00) SARGable date bounds.
-- Target:    SQL Server 2014+
-- ==========================================================================================

ALTER PROCEDURE [dbo].[COLGetDIANInvoices]
    @FacilityId    NVARCHAR(50) = NULL,
    @InvoiceGuid   NVARCHAR(50) = NULL,
    @StartDate     DATE         = NULL,
    @EndDate       DATE         = NULL,
    @InvoiceType   VARCHAR(5)   = NULL,
    @InvoiceNumber NVARCHAR(20) = NULL,
    @PayerId       NVARCHAR(50) = NULL,
    @PatientId     NVARCHAR(50) = NULL,
    @DianStatus    NVARCHAR(50) = NULL,
    @PatientVisit  NVARCHAR(50) = NULL,
    @ClaimGuid     NVARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    -- Pre-compute Colombia (-05:00) DATETIMEOFFSET bounds to avoid implicit +00:00 UTC shift
    DECLARE @StartOffset DATETIMEOFFSET(7) = CASE
        WHEN @StartDate IS NOT NULL THEN TODATETIMEOFFSET(CAST(@StartDate AS DATETIME2(7)), '-05:00')
        ELSE NULL
    END;

    DECLARE @EndOffsetExclusive DATETIMEOFFSET(7) = CASE
        WHEN @EndDate IS NOT NULL THEN TODATETIMEOFFSET(CAST(DATEADD(DAY, 1, @EndDate) AS DATETIME2(7)), '-05:00')
        ELSE NULL
    END;

    SELECT
        inv.InvoiceGuid,
        inv.FacilityId,
        inv.IssueDateTime,
        inv.DueDate,
        inv.InvoicePrefix,
        inv.InvoiceNumber,
        inv.InvoiceType,
        inv.OperationType,
        inv.DianStatus,
        inv.PayerId,
        ISNULL(pyr.PayerName, pnm.PatientFullName) AS PayerName,
        inv.PatientId,
        pnm.PatientFullName,
        inv.CUFE,
        inv.CUDE,
        inv.ResolutionNumber,
        -- Adjustment Note References
        inv.SourceInvoiceGuid,
        inv.ReasonCode,
        inv.ReasonDescription,
        inv.ReferencedInvoiceNumber,
        inv.ReferencedCUFE,
        -- Full UBL 2.1 Financial Pillars
        inv.GrossAmount,
        inv.DiscountAmount,
        inv.TaxableAmount,
        inv.TaxAmount,
        inv.CopayOrCuotaAmount,
        inv.NetAmount,
        inv.DianResponseCode,
        inv.DianResponseDescription,
        inv.QrCodeUrl,
        -- Encounter & Claim Traceability
        inv.PatientVisit,
        inv.ClaimGuid
    FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoices] inv WITH (NOLOCK)
    INNER JOIN ClinicalGeniusEhr.[dbo].[PatientTable] pat WITH (NOLOCK)
        ON pat.RecordUniqueId = inv.PatientId
    CROSS APPLY (
        SELECT LTRIM(RTRIM(
            ISNULL(pat.PatientFirstName, N'')
            + ISNULL(N' ' + NULLIF(LTRIM(RTRIM(pat.PatientMiddleName)), N''), N'')
            + ISNULL(N' ' + NULLIF(LTRIM(RTRIM(pat.PatientLastName)), N''), N'')
        )) AS PatientFullName
    ) pnm
    OUTER APPLY (
        SELECT TOP (1)
            pys.PayerName
        FROM ClinicalGeniusSupplyChain.[dbo].[PayerClaims] pyc WITH (NOLOCK)
        INNER JOIN ClinicalGeniusEhr.[dbo].[PatientPayers] ppy WITH (NOLOCK)
            ON ppy.PatientPayerGuid = pyc.PayerGuid
        INNER JOIN ClinicalGeniusSupplyChain.[dbo].[InsurancePlans] isp WITH (NOLOCK)
            ON isp.PlanGuid = ppy.PayerPlan
        LEFT JOIN ClinicalGeniusSupplyChain.[dbo].[InsuranceContracts] isc WITH (NOLOCK)
            ON isc.ContractGuid = isp.ContractGuid
        INNER JOIN ClinicalGeniusSupplyChain.[dbo].[Payers] pys WITH (NOLOCK)
            ON pys.PayerGuid = COALESCE(isc.PayerGuid, isp.PayerGuid)
        WHERE inv.ClaimGuid <> N'Patient'
          AND pyc.ClaimGuid = inv.ClaimGuid
    ) pyr
    WHERE (@FacilityId IS NULL OR inv.FacilityId = @FacilityId)
      AND (@InvoiceGuid IS NULL OR inv.InvoiceGuid = @InvoiceGuid)
      AND (@StartOffset IS NULL OR inv.IssueDateTime >= @StartOffset)
      AND (@EndOffsetExclusive IS NULL OR inv.IssueDateTime < @EndOffsetExclusive)
      AND (@InvoiceType IS NULL OR inv.InvoiceType = @InvoiceType)
      AND (@InvoiceNumber IS NULL OR inv.InvoiceNumber = @InvoiceNumber)
      AND (@PayerId IS NULL OR inv.PayerId = @PayerId)
      AND (@PatientId IS NULL OR inv.PatientId = @PatientId)
      AND (@DianStatus IS NULL OR inv.DianStatus = @DianStatus)
      AND (@PatientVisit IS NULL OR inv.PatientVisit = @PatientVisit)
      AND (@ClaimGuid IS NULL OR inv.ClaimGuid = @ClaimGuid)
    OPTION (RECOMPILE);
END;
GO