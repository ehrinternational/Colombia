USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'[odata].[InsertFeeManagementAudit]', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE [odata].[InsertFeeManagementAudit] AS RETURN 0;');
GO

-- ==============================================================================
-- Procedure: InsertFeeManagementAudit
-- Purpose: Atomically locks PatientTransactions, logs authoritative prior state 
--          to FeeManagementAudits, and recalculates TaxAmount and NetAmount.
-- ==============================================================================
ALTER PROCEDURE [odata].[InsertFeeManagementAudit]
    @AuditId           NVARCHAR(100) = NULL,
    @TransactionGuid   NVARCHAR(50)  = NULL,
    @ActionType        NVARCHAR(50)  = NULL,
    @NewWorkflowStatus NVARCHAR(50)  = NULL,
    @NewAmount         NVARCHAR(20)  = NULL,
    @UserName          NVARCHAR(100) = NULL,
    @OldWorkflowStatus NVARCHAR(50)  = NULL,
    @OldAmount         NVARCHAR(20)  = NULL,
    @ReasonCode        NVARCHAR(100) = NULL,
    @InternalNotes     NVARCHAR(MAX) = NULL,
    @UserId            NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @AuditId           = LTRIM(RTRIM(@AuditId));
    SET @TransactionGuid   = LTRIM(RTRIM(@TransactionGuid));
    SET @ActionType        = LTRIM(RTRIM(@ActionType));
    SET @NewWorkflowStatus = NULLIF(LTRIM(RTRIM(@NewWorkflowStatus)), N'');
    SET @OldWorkflowStatus = NULLIF(LTRIM(RTRIM(@OldWorkflowStatus)), N'');
    SET @ReasonCode        = NULLIF(LTRIM(RTRIM(@ReasonCode)), N'');
    SET @InternalNotes     = NULLIF(LTRIM(RTRIM(@InternalNotes)), N'');

    DECLARE @EffectiveUserId NVARCHAR(100) = COALESCE(NULLIF(LTRIM(RTRIM(@UserId)), N''), NULLIF(LTRIM(RTRIM(@UserName)), N''), N'System');
    DECLARE @TranCount       INT           = @@TRANCOUNT;
    DECLARE @Now             DATETIME      = GETDATE();

    DECLARE @DianBatchId       NVARCHAR(50);
    DECLARE @RipsBatchId       NVARCHAR(50);
    DECLARE @DbOldWorkflow     NVARCHAR(50);
    DECLARE @DbOldAmount       DECIMAL(18, 4);
    DECLARE @EffectiveWorkflow NVARCHAR(50);
    DECLARE @Quantity          DECIMAL(18, 4) = 1.0000;
    DECLARE @EffectiveTaxRate  DECIMAL(18, 8) = 0.00000000;
    DECLARE @RawDiscount       DECIMAL(18, 2) = 0.00;
    DECLARE @RawDispensing     DECIMAL(18, 2) = 0.00;

    DECLARE @CandidateAmount   DECIMAL(18, 4) = 0.0000;
    DECLARE @EffectiveNewAmt   DECIMAL(18, 4) = 0.0000;
    DECLARE @LineGross         DECIMAL(18, 2) = 0.00;
    DECLARE @EffectiveDiscount DECIMAL(18, 2) = 0.00;
    DECLARE @TaxableSubtotal   DECIMAL(18, 2) = 0.00;
    DECLARE @EffectiveDispense DECIMAL(18, 2) = 0.00;
    DECLARE @pNewAmount DECIMAL(18,4) = TRY_CONVERT(DECIMAL(18,4), NULLIF(LTRIM(RTRIM(@NewAmount)), N''));
    DECLARE @pOldAmount DECIMAL(18,4) = TRY_CONVERT(DECIMAL(18,4), NULLIF(LTRIM(RTRIM(@OldAmount)), N''));
    DECLARE @CalculatedTax     DECIMAL(18, 4) = 0.0000;
    DECLARE @CalculatedNet     DECIMAL(18, 4) = 0.0000;

    BEGIN TRY
        IF @TranCount = 0
            BEGIN TRANSACTION;
        ELSE
            SAVE TRANSACTION sp_InsertFeeManagementAudit;

        SELECT TOP (1)
            @DianBatchId      = NULLIF(LTRIM(RTRIM(pt.DIANInvoiceBatchId)), N''),
            @RipsBatchId      = NULLIF(LTRIM(RTRIM(pt.RIPSBatchId)), N''),
            @DbOldWorkflow    = NULLIF(LTRIM(RTRIM(pt.CurrentWorkflowStatus)), N''),
            @DbOldAmount      = pt.PerItemChargeAmount,
            @Quantity         = CASE
                WHEN ISNULL(pt.TransactionQuantity, 0.0000) > 0.0000 THEN pt.TransactionQuantity
                ELSE 1.0000
            END,
            @EffectiveTaxRate = CASE
                WHEN ISNULL(pt.TaxRate, 0) <= 0 THEN 0.00000000
                WHEN pt.TaxRate <= 1 THEN pt.TaxRate
                ELSE pt.TaxRate / 100.0
            END,
            @RawDiscount      = ROUND(CASE WHEN ISNULL(pt.DiscountAmount, 0.00) > 0.00 THEN pt.DiscountAmount ELSE 0.00 END, 2),
            @RawDispensing    = ROUND(CASE WHEN ISNULL(pt.DispensingValue, 0.00) > 0.00 THEN pt.DispensingValue ELSE 0.00 END, 2)
        FROM ClinicalGeniusSupplyChain.[dbo].[PatientTransactions] pt WITH (UPDLOCK, ROWLOCK)
        WHERE pt.TransactionGuid = @TransactionGuid;

        -- Prevent mutating fees that have already been locked onto a DIAN invoice or RIPS batch
        IF @DianBatchId IS NULL AND @RipsBatchId IS NULL
        BEGIN
            SET @EffectiveWorkflow = COALESCE(@NewWorkflowStatus, @DbOldWorkflow, @OldWorkflowStatus, N'Pending');

            IF @EffectiveWorkflow = N'Rejected'
            BEGIN
                SET @EffectiveNewAmt   = 0.0000;
                SET @EffectiveDiscount = 0.00;
                SET @EffectiveDispense = 0.00;
                SET @CalculatedTax     = 0.0000;
                SET @CalculatedNet     = 0.0000;
            END
            ELSE
            BEGIN
                SET @CandidateAmount   = COALESCE(@pNewAmount, @DbOldAmount, 0.0000);
                SET @EffectiveNewAmt   = CASE WHEN @CandidateAmount > 0.0000 THEN @CandidateAmount ELSE 0.0000 END;
                SET @LineGross         = ROUND(@Quantity * @EffectiveNewAmt, 2);
                SET @EffectiveDiscount = CASE WHEN @RawDiscount > @LineGross THEN @LineGross ELSE @RawDiscount END;
                SET @TaxableSubtotal   = @LineGross - @EffectiveDiscount;
                SET @EffectiveDispense = @RawDispensing;
                SET @CalculatedTax     = CASE
                    WHEN @EffectiveTaxRate > 0 AND @TaxableSubtotal > 0.00
                        THEN ROUND(@TaxableSubtotal * @EffectiveTaxRate, 2)
                    ELSE 0.00
                END;
                SET @CalculatedNet     = @TaxableSubtotal + @CalculatedTax + @EffectiveDispense;
            END

            INSERT INTO ClinicalGeniusSupplyChain.[dbo].[FeeManagementAudits] (
                AuditId,
                TransactionGuid,
                ActionTimestamp,
                ActionByUser,
                ActionType,
                OldWorkflowStatus,
                NewWorkflowStatus,
                OldAmount,
                NewAmount,
                ReasonCode,
                InternalNotes
            )
            VALUES (
                @AuditId,
                @TransactionGuid,
                @Now,
                @EffectiveUserId,
                @ActionType,
                COALESCE(@DbOldWorkflow, @OldWorkflowStatus),
                @EffectiveWorkflow,
                COALESCE(@DbOldAmount, @pOldAmount, 0.0000),
                @EffectiveNewAmt,
                @ReasonCode,
                @InternalNotes
            );

            UPDATE ClinicalGeniusSupplyChain.[dbo].[PatientTransactions]
            SET
                CurrentWorkflowStatus = @EffectiveWorkflow,
                ApprovedForBilling    = CASE WHEN @EffectiveWorkflow = N'Approved' THEN 1 ELSE 0 END,
                PerItemChargeAmount   = @EffectiveNewAmt,
                DiscountAmount        = @EffectiveDiscount,
                DispensingValue       = @EffectiveDispense,
                TaxAmount             = @CalculatedTax,
                NetAmount             = @CalculatedNet,
                DateTimeLastUpdated   = @Now,
                LastUpdatedBy         = @EffectiveUserId
            WHERE TransactionGuid = @TransactionGuid;
        END

        IF @TranCount = 0
            COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @TranCount = 0 AND XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        ELSE IF @TranCount > 0 AND XACT_STATE() = 1
            ROLLBACK TRANSACTION sp_InsertFeeManagementAudit;

        THROW;
    END CATCH;
END;
GO
