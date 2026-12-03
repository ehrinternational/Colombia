USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'[odata].[COLGetDianNumberingResolutions]', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE [odata].[COLGetDianNumberingResolutions] AS RETURN 0;');
GO

ALTER PROCEDURE [odata].[COLGetDianNumberingResolutions]
    @FacilityId     NVARCHAR(50) =NULL,
    @ResolutionGuid NVARCHAR(50) = NULL,
    @DocumentType   NVARCHAR(5) = NULL,
    @Active         NVARCHAR(5) =NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        dnr.ResolutionGuid,
        dnr.FacilityId,
        dnr.DocumentType,
        dnr.Prefix,
        dnr.ResolutionNumber,
        dnr.RangeFrom,
        dnr.RangeTo,
        dnr.LastUsedNumber,
        dnr.ValidFrom,
        dnr.ValidTo,
        dnr.TechnicalKey,
        dnr.Environment,
        dnr.Description,
        dnr.IsDefault,
        dnr.Active,
        dnr.DateTimeEntered,
        dnr.DateTimeLastUpdated,
        dnr.LastUpdatedBy
    FROM ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions] dnr WITH (NOLOCK)
    WHERE (@FacilityId     IS NULL OR dnr.FacilityId     = @FacilityId)
      AND (@Active        IS NULL OR dnr.Active         = @Active)
      AND (@DocumentType   IS NULL OR dnr.DocumentType   = @DocumentType)
      AND (@ResolutionGuid IS NULL OR dnr.ResolutionGuid = @ResolutionGuid)
    OPTION (RECOMPILE);
END;
GO
