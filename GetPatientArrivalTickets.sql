USE [ClinicalGeniusEhr];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

ALTER PROCEDURE [dbo].[GetPatientArrivalTickets]
    @FacilityId     NVARCHAR(50),
    @DepartmentGuid NVARCHAR(50),
    @QueueStatus    VARCHAR(20)  = NULL,
    @ArrivalDate    DATE         = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @DepartmentTicketId NVARCHAR(50);
    SET @DepartmentTicketId = (
        SELECT TOP 1 dpt.TicketId
        FROM ClinicalGeniusSupplyChain.dbo.Departments dpt WITH (NOLOCK)
        WHERE dpt.DepartmentGuid = @DepartmentGuid
    );

    SELECT
        t.TicketGuid,
        t.TicketNumber,
        ISNULL(t.PatientId, ISNULL(matchDoc.PatientId, matchName.PatientId)) AS PatientId,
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
    FROM ClinicalGeniusEhr.[dbo].[PatientArrivalTickets] t WITH (NOLOCK)
    -- Match the patient's scanned documents
    OUTER APPLY (
        SELECT TOP (1)
            pat.RecordUniqueId AS PatientId
        FROM ClinicalGeniusEhr.[dbo].[PatientTable] pat WITH (NOLOCK)
        WHERE pat.HospitalGuid = @FacilityId
          AND pat.PrimaryIdNumber = t.DocumentType
          AND pat.PtSSN = t.DocumentNumber
    ) matchDoc
    -- Match the patient's DOB and names
    OUTER APPLY (
        SELECT TOP (1)
            pat.RecordUniqueId AS PatientId
        FROM ClinicalGeniusEhr.[dbo].[PatientTable] pat WITH (NOLOCK)
        WHERE pat.HospitalGuid = @FacilityId
          AND pat.PatientDOB = t.DateOfBirth
          AND pat.PatientSex = CASE
              WHEN t.BiologicalSex = 'M' THEN 'Male'
              WHEN t.BiologicalSex = 'F' THEN 'Female'
              ELSE 'Indeterminate'
          END
          AND UPPER(pat.PatientFirstName) = UPPER(t.FirstName)
          AND UPPER(pat.PatientMiddleName) = UPPER(t.FirstLastName)
    ) matchName
    WHERE t.TicketId = @DepartmentTicketId
      AND (@QueueStatus IS NULL OR t.QueueStatus = @QueueStatus)
      AND (@ArrivalDate IS NULL OR (t.ArrivalDateTime >= @ArrivalDate AND t.ArrivalDateTime < DATEADD(DAY, 1, @ArrivalDate)))
    OPTION (RECOMPILE);
END;
GO