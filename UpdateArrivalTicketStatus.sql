USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'[odata].[UpdateArrivalTicketStatus]', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE [odata].[UpdateArrivalTicketStatus] AS RETURN 0;');
GO

ALTER PROCEDURE [odata].[UpdateArrivalTicketStatus]
    @TicketGuid   NVARCHAR(100) = NULL,
    @QueueStatus  NVARCHAR(20)  = NULL,
    @UpdatedBy    NVARCHAR(100) = NULL,
    @PatientVisit NVARCHAR(50)  = NULL,
    @PatientId    NVARCHAR(50)  = NULL,
    @UserId       NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SET @QueueStatus = NULLIF(LTRIM(RTRIM(@QueueStatus)), N'');
    SET @UserId      = NULLIF(LTRIM(RTRIM(@UserId)), N'');
    SET @UpdatedBy   = NULLIF(LTRIM(RTRIM(@UpdatedBy)), N'');

    UPDATE ClinicalGeniusSupplyChain.[dbo].[PatientArrivalTickets] WITH (UPDLOCK, ROWLOCK)
    SET
        QueueStatus         = COALESCE(@QueueStatus, QueueStatus),
        PatientVisit        = COALESCE(NULLIF(@PatientVisit, N''), PatientVisit),
        PatientId           = COALESCE(NULLIF(@PatientId, N''), PatientId),
        LastUpdatedBy       = COALESCE(@UserId, @UpdatedBy, LastUpdatedBy),
        DateTimeLastUpdated = GETDATE()
    WHERE TicketGuid = @TicketGuid;
END;
GO
