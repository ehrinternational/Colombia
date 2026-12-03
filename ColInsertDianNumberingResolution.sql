USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'[odata].[COLInsertDianNumberingResolution]', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE [odata].[COLInsertDianNumberingResolution] AS RETURN 0;');
GO

ALTER PROCEDURE [odata].[COLInsertDianNumberingResolution]
    @ResolutionGuid   NVARCHAR(50)  = NULL,
    @FacilityId       NVARCHAR(50)  = NULL,
    @DocumentType     NVARCHAR(5)   = NULL,
    @Prefix           NVARCHAR(5)   = NULL,
    @ResolutionNumber NVARCHAR(50)  = NULL,
    @RangeFrom        NVARCHAR(50)  = NULL,
    @RangeTo          NVARCHAR(50)  = NULL,
    @LastUsedNumber   NVARCHAR(50)  = NULL,
    @ValidFrom        NVARCHAR(20)  = NULL,
    @ValidTo          NVARCHAR(20)  = NULL,
    @TechnicalKey     NVARCHAR(128) = NULL,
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
