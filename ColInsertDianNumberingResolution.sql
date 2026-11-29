USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ==========================================================================================
-- Procedure: [dbo].[COLInsertDianNumberingResolution]
-- Purpose:   Inserts a DIAN numbering resolution ('01', '91', '92') using the OData-supplied
--            @ResolutionGuid and atomically clears any prior active default for the same
--            FacilityId + DocumentType. Emits no SELECT result sets for OData datainsert.
-- Target:    SQL Server 2014+
-- ==========================================================================================

ALTER PROCEDURE [dbo].[COLInsertDianNumberingResolution]
    @ResolutionGuid   NVARCHAR(50),
    @FacilityId       NVARCHAR(50),
    @DocumentType     VARCHAR(5),
    @Prefix           NVARCHAR(5),
    @ResolutionNumber NVARCHAR(50)  = NULL,
    @RangeFrom        BIGINT,
    @RangeTo          BIGINT,
    @LastUsedNumber   BIGINT        = NULL,
    @ValidFrom        DATE          = NULL,
    @ValidTo          DATE          = NULL,
    @TechnicalKey     NVARCHAR(128) = NULL,
    @Environment      VARCHAR(10),
    @Description      NVARCHAR(200) = NULL,
    @IsDefault        BIT           = 1,
    @Active           BIT           = 1,
    @UserId           NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @TranCount INT      = @@TRANCOUNT;
    DECLARE @Now       DATETIME = GETDATE();

    SET @Prefix    = UPPER(LTRIM(RTRIM(@Prefix)));
    SET @Active    = ISNULL(@Active, 1);
    SET @IsDefault = CASE WHEN @Active = 0 THEN 0 ELSE ISNULL(@IsDefault, 1) END;
    SET @UserId    = ISNULL(NULLIF(LTRIM(RTRIM(@UserId)), N''), N'System');

    BEGIN TRY
        IF @TranCount = 0
            BEGIN TRANSACTION;
        ELSE
            SAVE TRANSACTION sp_COLInsertDianNumRes;

        IF @Active = 1 AND @IsDefault = 1
        BEGIN
            UPDATE ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions] WITH (UPDLOCK, ROWLOCK)
            SET
                IsDefault           = 0,
                DateTimeLastUpdated = @Now,
                LastUpdatedBy       = @UserId
            WHERE FacilityId = @FacilityId
              AND DocumentType = @DocumentType
              AND Active = 1
              AND IsDefault = 1;
        END

        INSERT INTO ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions] (
            ResolutionGuid, FacilityId, DocumentType, Prefix, ResolutionNumber,
            RangeFrom, RangeTo, LastUsedNumber, ValidFrom, ValidTo,
            TechnicalKey, Environment, [Description], IsDefault, Active,
            DateTimeEntered, DateTimeLastUpdated, LastUpdatedBy
        )
        VALUES (
            @ResolutionGuid, @FacilityId, @DocumentType, @Prefix, NULLIF(LTRIM(RTRIM(@ResolutionNumber)), N''),
            @RangeFrom, @RangeTo, ISNULL(@LastUsedNumber, @RangeFrom - 1), @ValidFrom, @ValidTo,
            NULLIF(LTRIM(RTRIM(@TechnicalKey)), N''), @Environment, NULLIF(LTRIM(RTRIM(@Description)), N''), @IsDefault, @Active,
            @Now, @Now, @UserId
        );

        IF @TranCount = 0
            COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @TranCount = 0 AND XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        ELSE IF @TranCount > 0 AND XACT_STATE() = 1
            ROLLBACK TRANSACTION sp_COLInsertDianNumRes;

        THROW;
    END CATCH;
END;
GO