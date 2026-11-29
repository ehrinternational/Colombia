USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ==========================================================================================
-- Procedure: [dbo].[GetFeeManagementAudits]
-- Purpose:   Retrieves the deterministic audit ledger history for a specific transaction.
-- Target:    SQL Server 2014+
-- ==========================================================================================
ALTER PROCEDURE [dbo].[GetFeeManagementAudits]
    @TransactionGuid NVARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        fma.AuditId,
        fma.ActionTimestamp,
        fma.ActionByUser,
        fma.ActionType,
        fma.OldWorkflowStatus,
        fma.NewWorkflowStatus,
        fma.OldAmount,
        fma.NewAmount,
        fma.ReasonCode,
        fma.InternalNotes
    FROM ClinicalGeniusSupplyChain.[dbo].[FeeManagementAudits] fma WITH(NOLOCK)
    WHERE fma.TransactionGuid = @TransactionGuid
END;
GO