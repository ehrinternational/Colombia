USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

ALTER PROCEDURE [dbo].[COLGetDianNumberingResolutions]
    @FacilityId     NVARCHAR(50),
    @ResolutionGuid NVARCHAR(50) = NULL,
    @DocumentType   VARCHAR(5),
    @Active         BIT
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
    WHERE dnr.FacilityId = @FacilityId
      AND dnr.Active = @Active
      AND dnr.DocumentType = @DocumentType
      AND (@ResolutionGuid IS NULL OR dnr.ResolutionGuid = @ResolutionGuid)
    OPTION (RECOMPILE);
END;
GO