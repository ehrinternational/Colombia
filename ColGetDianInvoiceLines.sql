USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'[odata].[COLGetDianInvoiceLines]', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE [odata].[COLGetDianInvoiceLines] AS RETURN 0;');
GO

ALTER PROCEDURE [odata].[COLGetDianInvoiceLines]
    @InvoiceGuid NVARCHAR(50)=null,
    @FacilityId  NVARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SET @InvoiceGuid = LTRIM(RTRIM(@InvoiceGuid));
    SET @FacilityId = NULLIF(LTRIM(RTRIM(@FacilityId)), N'');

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
        dil.TransactionGuid,
        dil.FacilityId
    FROM [dbo].[DianInvoiceLines] dil
    WHERE dil.InvoiceGuid = @InvoiceGuid
      AND (@FacilityId IS NULL OR dil.FacilityId = @FacilityId)
    ORDER BY dil.LineNumber ASC, dil.InvoiceLineGuid ASC;
END;
GO
