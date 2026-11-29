USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

ALTER PROCEDURE [dbo].[ColGetAccidents]
    @AccidentGuid NVARCHAR(50) = NULL,
    @PatientVisit NVARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        acc.AccidentGuid,
        acc.PatientVisit,
        acc.AccidentType,
        acc.[Description],
        acc.Arl,
        acc.ArlNumber,
        acc.FuratNumber,
        acc.[DateTime],
        acc.[Zone],
        acc.AccLocation,
        acc.StateCode,
        acc.[State],
        acc.MunicipalCode,
        acc.Municipality,
        acc.SubType,
        acc.[Condition],
        acc.Insurance,
        acc.VehicleType,
        acc.LicensePlate,
        acc.InsuranceCode,
        acc.Policy,
        acc.[Limit],
        acc.PolicyStart,
        acc.PolicyEnd,
        acc.RegistroSIRAS,
        acc.DocumentType,
        acc.DocumentNumber,
        acc.OwnerName,
        acc.OwnerSecondName,
        acc.OwnerMiddleName,
        acc.OwnerLastName,
        acc.OwnerAddress,
        acc.OwnerPhone,
        acc.OwnerStateCode,
        acc.OwnerState,
        acc.OwnerMunicipalityCode,
        acc.OwnerMunicipality,
        acc.DriverDocumentType,
        acc.DriverDocumentNumber,
        acc.DriverName,
        acc.DriverSecondName,
        acc.DriverMiddleName,
        acc.DriverLastName,
        acc.DriverAddress,
        acc.DriverTelephone,
        acc.DriverStateCode,
        acc.DriverState,
        acc.DriverMunicipalCode,
        acc.DriverMunicipality,
        acc.CreatedDate,
        acc.CreatedBy,
        acc.ModifiedDate,
        acc.ModifiedBy
    FROM ClinicalGeniusSupplyChain.[dbo].[Accident] acc
    WHERE (@AccidentGuid IS NULL OR acc.AccidentGuid = @AccidentGuid)
      AND (@PatientVisit IS NULL OR acc.PatientVisit = @PatientVisit)
    OPTION (RECOMPILE);
END;
GO