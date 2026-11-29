USE [ClinicalGeniusEhr];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

ALTER PROCEDURE [dbo].[UpdateArrivalTicketStatus]
    @TicketGuid   NVARCHAR(50),
    @QueueStatus  VARCHAR(20)   = NULL,
    @UserId       NVARCHAR(100) = NULL,
    @UpdatedBy    NVARCHAR(100) = NULL,
    @PatientVisit NVARCHAR(50)  = NULL,
    @PatientId    NVARCHAR(50)  = NULL
AS
BEGIN
    SET NOCOUNT ON;

    UPDATE ClinicalGeniusEhr.[dbo].[PatientArrivalTickets] WITH (UPDLOCK, ROWLOCK)
    SET
        QueueStatus         = COALESCE(@QueueStatus, QueueStatus),
        PatientVisit        = COALESCE(NULLIF(@PatientVisit, N''), PatientVisit),
        PatientId           = COALESCE(NULLIF(@PatientId, N''), PatientId),
        LastUpdatedBy       = COALESCE(@UserId, @UpdatedBy, LastUpdatedBy),
        DateTimeLastUpdated = GETDATE()
    WHERE TicketGuid = @TicketGuid;
END;
GO