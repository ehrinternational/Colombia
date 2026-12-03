USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'[odata].[GetFeeManagementAudits]', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE [odata].[GetFeeManagementAudits] AS RETURN 0;');
GO

-- ==============================================================================
-- Procedure: GetFeeManagementAudits
-- Purpose: Retrieves the deterministic ledger history for a specific transaction.
-- ==============================================================================
ALTER PROCEDURE [odata].[GetFeeManagementAudits]
    @AuditId nvarchar(100)=NULL,
    @TransactionGuid NVARCHAR(50)=NULL
AS
BEGIN
    SET NOCOUNT ON;

    SET @TransactionGuid = LTRIM(RTRIM(@TransactionGuid));

    SELECT 
        AuditId, 
        ActionTimestamp, 
        ActionByUser, 
        ActionType, 
        OldWorkflowStatus, 
        NewWorkflowStatus, 
        OldAmount, 
        NewAmount, 
        ReasonCode, 
        InternalNotes
    FROM FeeManagementAudits
    WHERE TransactionGuid = @TransactionGuid
    ORDER BY ActionTimestamp DESC, AuditId DESC;

END;
GO
