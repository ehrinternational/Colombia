USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ==========================================================================================
-- FEE MANAGEMENT & PRE-GLOSA AUDIT LEDGER SCHEMA
-- TARGET ARCHITECTURE: SQL Server 2014+
-- ==========================================================================================

BEGIN
    CREATE TABLE [dbo].[FeeManagementAudits] (
        AuditId           NVARCHAR(50),
        TransactionGuid   NVARCHAR(50)   NOT NULL,
        ActionTimestamp   DATETIME       NOT NULL,
        ActionByUser      NVARCHAR(100)  NOT NULL,
        ActionType        NVARCHAR(50)   NOT NULL,
        OldWorkflowStatus NVARCHAR(50)   NULL,
        NewWorkflowStatus NVARCHAR(50)   NULL,
        OldAmount         DECIMAL(18, 4) NULL,
        NewAmount         DECIMAL(18, 4) NULL,
        ReasonCode        NVARCHAR(100)  NULL,
        InternalNotes     NVARCHAR(MAX)  NULL
    );
END;
GO
