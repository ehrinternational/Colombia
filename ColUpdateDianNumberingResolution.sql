USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'[odata].[COLUpdateDianNumberingResolution]', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE [odata].[COLUpdateDianNumberingResolution] AS RETURN 0;');
GO

-- ==========================================================================================
-- Procedure: [dbo].[COLUpdateDianNumberingResolution]
-- Purpose:   Updates or soft-deletes a DIAN numbering resolution ('01', '91', '92') and
--            atomically clears any prior active default when IsDefault = 1 on an active row.
--            Supports partial OData dataupdate calls and emits no SELECT result sets.
-- Target:    SQL Server 2014+
-- ==========================================================================================

ALTER PROCEDURE [odata].[COLUpdateDianNumberingResolution]
    @ResolutionGuid   NVARCHAR(50),
    @FacilityId       NVARCHAR(50)  = NULL,
    @DocumentType     NVARCHAR(5)   = NULL,
    @Prefix           NVARCHAR(5)   = NULL,
    @ResolutionNumber NVARCHAR(50)  = NULL,
    @RangeFrom        NVARCHAR(50)  = NULL,
    @RangeTo          NVARCHAR(50)  = NULL,
    @LastUsedNumber   NVARCHAR(50)  = NULL,
    @ValidFrom        NVARCHAR(20)  = NULL,
    @ValidTo          NVARCHAR(20)  = NULL,
    @TechnicalKey     NVARCHAR(200) = NULL,
    @Environment      NVARCHAR(10)  = NULL,
    @Description      NVARCHAR(200) = NULL,
    @IsDefault        NVARCHAR(10)  = NULL,
    @Active           NVARCHAR(10)  = NULL,
    @UserId           NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @TranCount INT      = @@TRANCOUNT;
    DECLARE @Now       DATETIME = GETDATE();

    SET @DocumentType     = NULLIF(LTRIM(RTRIM(@DocumentType)), '');
    SET @Prefix           = UPPER(NULLIF(LTRIM(RTRIM(@Prefix)), N''));
    SET @Environment      = NULLIF(LTRIM(RTRIM(@Environment)), '');
    SET @ResolutionNumber = NULLIF(LTRIM(RTRIM(@ResolutionNumber)), N'');
    SET @TechnicalKey     = NULLIF(LTRIM(RTRIM(@TechnicalKey)), N'');
    SET @UserId           = ISNULL(NULLIF(LTRIM(RTRIM(@UserId)), N''), N'System');

    BEGIN TRY
        IF @TranCount = 0
            BEGIN TRANSACTION;
        ELSE
            SAVE TRANSACTION sp_COLUpdateDianNumRes;

        -- Clear prior default when the target row's effective state is Active = 1 and IsDefault = 1
        UPDATE other
        SET
            other.IsDefault           = 0,
            other.DateTimeLastUpdated = @Now,
            other.LastUpdatedBy       = @UserId
        FROM ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions] other WITH (UPDLOCK, ROWLOCK)
        INNER JOIN ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions] curr WITH (UPDLOCK, ROWLOCK)
            ON curr.ResolutionGuid = @ResolutionGuid
           AND other.FacilityId = COALESCE(NULLIF(LTRIM(RTRIM(@FacilityId)), N''), curr.FacilityId)
           AND other.DocumentType = COALESCE(@DocumentType, curr.DocumentType)
        WHERE COALESCE(@Active, curr.Active) = 1
          AND COALESCE(@IsDefault, curr.IsDefault) = 1
          AND other.Active = 1
          AND other.IsDefault = 1
          AND other.ResolutionGuid <> @ResolutionGuid;

        UPDATE ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions] WITH (UPDLOCK, ROWLOCK)
        SET
            DocumentType        = COALESCE(@DocumentType, DocumentType),
            Prefix              = COALESCE(@Prefix, Prefix),
            ResolutionNumber    = COALESCE(@ResolutionNumber, ResolutionNumber),
            RangeFrom           = COALESCE(@RangeFrom, RangeFrom),
            RangeTo             = COALESCE(@RangeTo, RangeTo),
            LastUsedNumber      = COALESCE(@LastUsedNumber, LastUsedNumber),
            ValidFrom           = COALESCE(@ValidFrom, ValidFrom),
            ValidTo             = COALESCE(@ValidTo, ValidTo),
            TechnicalKey        = COALESCE(@TechnicalKey, TechnicalKey),
            Environment         = COALESCE(@Environment, Environment),
            [Description]       = CASE WHEN @Description IS NULL THEN [Description] ELSE NULLIF(LTRIM(RTRIM(@Description)), N'') END,
            IsDefault           = CASE WHEN COALESCE(@Active, Active) = 0 THEN 0 ELSE COALESCE(@IsDefault, IsDefault) END,
            Active              = COALESCE(@Active, Active),
            DateTimeLastUpdated = @Now,
            LastUpdatedBy       = @UserId
        WHERE ResolutionGuid = @ResolutionGuid;

        IF @TranCount = 0
            COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @TranCount = 0 AND XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        ELSE IF @TranCount > 0 AND XACT_STATE() = 1
            ROLLBACK TRANSACTION sp_COLUpdateDianNumRes;

        THROW;
    END CATCH;
END;
GO
