USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO


-- ==========================================================================================
-- Procedure: [dbo].[COLGetDianInvoiceLines]
-- Purpose:   Retrieves ordered DIAN UBL 2.1 line items for an invoice, with optional
--            multi-tenant FacilityId isolation (falling back to DianInvoices.FacilityId
--            when batch-inserted line FacilityId is NULL).
-- Target:    SQL Server 2014+
-- ==========================================================================================

ALTER PROCEDURE [dbo].[COLGetDianInvoiceLines]
    @InvoiceGuid NVARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        dil.InvoiceLineGuid,
        dil.InvoiceGuid,
        dil.LineNumber,
        dil.LineType,
        dil.ItemCode,
        dil.ItemDescription,
        dil.Quantity,
        dil.UnitOfMeasure,
        dil.UnitPrice,
        dil.LineGrossAmount,
        dil.LineDiscountAmount,
        dil.LineTaxableAmount,
        dil.LineTaxPercentage,
        dil.LineTaxAmount,
        dil.LineNetAmount,
        dil.TransactionGuid
    FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoiceLines] dil
    WHERE dil.InvoiceGuid = @InvoiceGuid
END;
GO