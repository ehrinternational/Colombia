USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'[odata].[GetPatientArrivalTickets]', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE [odata].[GetPatientArrivalTickets] AS RETURN 0;');
GO

ALTER PROCEDURE [odata].[GetPatientArrivalTickets]
    @TicketGuid     NVARCHAR(100) = NULL,
    @DepartmentGuid NVARCHAR(100) = NULL,
    @QueueStatus    NVARCHAR(20)  = NULL,
    @FacilityId     NVARCHAR(50)  = NULL,
    @ArrivalDate    NVARCHAR(20)  = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SET @DepartmentGuid = NULLIF(LTRIM(RTRIM(@DepartmentGuid)), N'');
    SET @QueueStatus    = NULLIF(LTRIM(RTRIM(@QueueStatus)), N'');
    SET @FacilityId     = NULLIF(LTRIM(RTRIM(@FacilityId)), N'');
    SET @ArrivalDate    = NULLIF(LTRIM(RTRIM(@ArrivalDate)), N'');

    DECLARE @DepartmentTicketId NVARCHAR(50);
    --SET @DepartmentTicketId = (
    --    SELECT TOP 1 dpt.TicketId
    --    FROM ClinicalGeniusSupplyChain.dbo.Departments dpt WITH (NOLOCK)
    --    WHERE dpt.DepartmentGuid = @DepartmentGuid
    --);

    SELECT
        t.TicketGuid,
        t.TicketNumber,
        ISNULL(t.PatientId, ISNULL(matchDoc.PatientId, matchName.PatientId)) AS PatientId,
        @DepartmentGuid AS DepartmentGuid,
        t.TicketId,
        t.DocumentType,
        t.DocumentNumber,
        t.FirstName,
        t.MiddleName,
        t.FirstLastName,
        t.SecondLastName,
        t.DateOfBirth,
        t.BiologicalSex,
        t.BloodType,
        t.RhFactor,
        t.DocumentIssueDate,
        t.DocumentExpirationDate,
        t.Nationality,
        t.KioskDeviceId,
        t.QueueStatus,
        t.ArrivalDateTime,
        t.DateTimeEntered,
        t.EnteredBy,
        t.LastUpdatedBy,
        t.DateTimeLastUpdated,
        ISNULL(t.PatientVisit, N'') AS PatientVisit
    FROM ClinicalGeniusSupplyChain.[dbo].[PatientArrivalTickets] t WITH (NOLOCK)
    -- Match the patient's scanned documents
    OUTER APPLY (
        SELECT TOP (1)
            pat.RecordUniqueId AS PatientId
        FROM ClinicalGeniusEhr.[dbo].[PatientTable] pat WITH (NOLOCK)
        WHERE pat.Hospital = @FacilityId
          AND pat.PrimaryIdNumber = t.DocumentType
          AND pat.PtSSN = t.DocumentNumber
    ) matchDoc
    -- Match the patient's DOB and names
    OUTER APPLY (
        SELECT TOP (1)
            pat.RecordUniqueId AS PatientId
        FROM ClinicalGeniusEhr.[dbo].[PatientTable] pat WITH (NOLOCK)
        WHERE pat.Hospital = @FacilityId
          AND pat.PatientDOB = t.DateOfBirth
          AND pat.PatientSex = CASE
              WHEN t.BiologicalSex = 'M' THEN 'Male'
              WHEN t.BiologicalSex = 'F' THEN 'Female'
              ELSE 'Indeterminate'
          END
          AND UPPER(pat.PatientFirstName) = UPPER(t.FirstName)
          AND UPPER(pat.PatientMiddleName) = UPPER(t.FirstLastName)
    ) matchName
    WHERE 1 = 1
    --  AND t.TicketId = @DepartmentTicketId   -- pendiente Dan: Departments.TicketId no existe
      AND (@QueueStatus IS NULL OR t.QueueStatus = @QueueStatus)
      AND (@ArrivalDate IS NULL OR (t.ArrivalDateTime >= @ArrivalDate AND t.ArrivalDateTime < DATEADD(DAY, 1, @ArrivalDate)))
    OPTION (RECOMPILE);
END;
GO
