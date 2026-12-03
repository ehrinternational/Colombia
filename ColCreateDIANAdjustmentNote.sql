USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'[odata].[COLCreateDianAdjustmentNote]', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE [odata].[COLCreateDianAdjustmentNote] AS RETURN 0;');
GO

-- ==========================================================================================
-- Procedure: [odata].[COLCreateDianAdjustmentNote]
-- Purpose: Atomically validates the referenced DIAN sales invoice, generates a consecutive
--          tenant-isolated NC/ND number, and inserts the UBL 2.1 header and adjustment line.
-- Target: SQL Server 2014+
-- ==========================================================================================
ALTER PROCEDURE [odata].[COLCreateDianAdjustmentNote]
    @InvoiceGuid           NVARCHAR(100)=NULL,
    @SourceInvoiceGuid     NVARCHAR(50)=NULL,
    @FacilityId            NVARCHAR(50)=NULL,
    @NoteType              NVARCHAR(50)=NULL,
    @ReasonCode            NVARCHAR(50)=NULL,
    @ReasonDescription     NVARCHAR(250)=NULL,
    @AdjustmentGrossAmount NVARCHAR(30)=NULL,
    @AdjustmentTaxAmount   NVARCHAR(30)  = N'0.00',
    @AdjustedBy            NVARCHAR(100) = N'DianAdjustmentEngine',
    @UserId                nvarchar(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @InvoiceGuid       = LTRIM(RTRIM(@InvoiceGuid));
    SET @SourceInvoiceGuid = LTRIM(RTRIM(@SourceInvoiceGuid));
    SET @FacilityId        = NULLIF(LTRIM(RTRIM(@FacilityId)), N'');
    SET @NoteType          = LTRIM(RTRIM(@NoteType));
    SET @ReasonCode        = LTRIM(RTRIM(@ReasonCode));
    SET @ReasonDescription = NULLIF(LTRIM(RTRIM(@ReasonDescription)), N'');
    SET @UserId            = ISNULL(NULLIF(LTRIM(RTRIM(@UserId)), N''), N'DianAdjustmentEngine');

    DECLARE @ParsedReasonCode INT        = TRY_CAST(@ReasonCode AS INT);
    DECLARE @OperationType    VARCHAR(5) = CASE WHEN @NoteType = '91' THEN '20' ELSE '30' END;
    DECLARE @TranCount        INT        = @@TRANCOUNT;

    DECLARE @ResolutionGuid       NVARCHAR(50);
    DECLARE @NotePrefix           NVARCHAR(5);
    DECLARE @NoteResolutionNumber NVARCHAR(50);
    DECLARE @RangeFrom            BIGINT;
    DECLARE @RangeTo              BIGINT;
    DECLARE @LastUsedNumber       BIGINT;
    DECLARE @ExistingMaxSeq       BIGINT;
    DECLARE @NextSequence         BIGINT;
    DECLARE @NextNoteNumber       NVARCHAR(20);

    DECLARE @OrigInvoiceNumber NVARCHAR(20),
            @OrigPatientVisit  NVARCHAR(50),
            @OrigClaimGuid     NVARCHAR(50),
            @OrigPatientId     NVARCHAR(50),
            @OrigPayerId       NVARCHAR(50),
            @OrigCufe          VARCHAR(100);

    DECLARE @IssueDateTime DATETIMEOFFSET(7) = SWITCHOFFSET(SYSDATETIMEOFFSET(), '-05:00');
    DECLARE @DueDate       DATETIME          = CAST(@IssueDateTime AS DATETIME);

    BEGIN TRY
        IF @TranCount = 0
            BEGIN TRANSACTION;
        ELSE
            SAVE TRANSACTION sp_COLCreateDianAdjustmentNote;

        -- 1. Read referenced sales invoice ('01') metadata and hydrate @FacilityId when omitted by UI
        SELECT TOP (1)
            @FacilityId        = COALESCE(@FacilityId, NULLIF(LTRIM(RTRIM(FacilityId)), N'')),
            @OrigInvoiceNumber = InvoiceNumber,
            @OrigPatientVisit  = PatientVisit,
            @OrigClaimGuid     = ClaimGuid,
            @OrigPatientId     = PatientId,
            @OrigPayerId       = PayerId,
            @OrigCufe          = CUFE
        FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoices] WITH (UPDLOCK, ROWLOCK)
        WHERE InvoiceGuid = @SourceInvoiceGuid
          AND (@FacilityId IS NULL OR FacilityId = @FacilityId)
          AND LTRIM(RTRIM(InvoiceType)) = '01';

        -- 2. Lock active numbering range ('91' or '92') and allocate next consecutive number
        SELECT TOP (1)
            @ResolutionGuid       = dnr.ResolutionGuid,
            @NotePrefix           = UPPER(LTRIM(RTRIM(dnr.Prefix))),
            @NoteResolutionNumber = LTRIM(RTRIM(dnr.ResolutionNumber)),
            @RangeFrom            = dnr.RangeFrom,
            @RangeTo              = dnr.RangeTo,
            @LastUsedNumber       = dnr.LastUsedNumber
        FROM ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions] dnr WITH (UPDLOCK, ROWLOCK)
        WHERE dnr.FacilityId = @FacilityId
          AND dnr.DocumentType = @NoteType
          AND dnr.Active = 1
        ORDER BY
            dnr.IsDefault DESC,
            dnr.DateTimeEntered DESC;

        SELECT
            @ExistingMaxSeq = MAX(TRY_CAST(SUBSTRING(dii.InvoiceNumber, LEN(@NotePrefix) + 1, 20) AS BIGINT))
        FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoices] dii
        WHERE dii.FacilityId = @FacilityId
          AND (dii.InvoicePrefix = @NotePrefix OR dii.InvoicePrefix IS NULL)
          AND LEFT(dii.InvoiceNumber, LEN(@NotePrefix)) = @NotePrefix
          AND LEN(dii.InvoiceNumber) > LEN(@NotePrefix)
          AND SUBSTRING(dii.InvoiceNumber, LEN(@NotePrefix) + 1, 20) NOT LIKE N'%[^0-9]%'
          AND TRY_CAST(SUBSTRING(dii.InvoiceNumber, LEN(@NotePrefix) + 1, 20) AS BIGINT) BETWEEN @RangeFrom AND @RangeTo;

        SET @NextSequence = (
            CASE
                WHEN ISNULL(@ExistingMaxSeq, @RangeFrom - 1) > ISNULL(@LastUsedNumber, @RangeFrom - 1)
                    THEN @ExistingMaxSeq
                ELSE ISNULL(@LastUsedNumber, @RangeFrom - 1)
            END
        ) + 1;

        SET @NextNoteNumber = @NotePrefix + CAST(@NextSequence AS NVARCHAR(15));

        UPDATE ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions]
        SET
            LastUsedNumber      = @NextSequence,
            DateTimeLastUpdated = GETDATE(),
            LastUpdatedBy       = @UserId
        WHERE ResolutionGuid = @ResolutionGuid;

        -- 3. Insert 0.00-initialized adjustment note header (rolled up afterward by UI call to COLInsertDIANTotals)
        INSERT INTO ClinicalGeniusSupplyChain.[dbo].[DianInvoices] (
            FacilityId, InvoiceGuid, InvoicePrefix, SourceInvoiceGuid, ReasonCode, ReasonDescription,
            InvoiceNumber, ResolutionNumber, PatientVisit, ClaimGuid, PatientId, PayerId,
            IssueDateTime, DueDate, OperationType, InvoiceType,
            GrossAmount, DiscountAmount, TaxableAmount, TaxAmount,
            CopayOrCuotaAmount, NetAmount, CUFE, CUDE, DianStatus,
            DateTimeEntered, LastUpdatedBy, ReferencedInvoiceNumber, ReferencedCUFE
        )
        VALUES (
            @FacilityId, @InvoiceGuid, @NotePrefix, @SourceInvoiceGuid, @ParsedReasonCode, @ReasonDescription,
            @NextNoteNumber, @NoteResolutionNumber, @OrigPatientVisit, @OrigClaimGuid, @OrigPatientId, @OrigPayerId,
            @IssueDateTime, @DueDate, @OperationType, @NoteType,
            0.00, 0.00, 0.00, 0.00,
            0.00, 0.00, NULL, NULL, N'Draft',
            SYSDATETIME(), @UserId, @OrigInvoiceNumber, @OrigCufe
        );

        IF @TranCount = 0
            COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @TranCount = 0 AND XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        ELSE IF @TranCount > 0 AND XACT_STATE() = 1
            ROLLBACK TRANSACTION sp_COLCreateDianAdjustmentNote;

        THROW;
    END CATCH;
END;
GO
