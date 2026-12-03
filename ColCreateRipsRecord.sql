USE [ClinicalGeniusSupplyChain];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID(N'[odata].[COLCreateRipsRecord]', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE [odata].[COLCreateRipsRecord] AS RETURN 0;');
GO

-- ==========================================================================================
-- Procedure: [dbo].[COLCreateRipsRecord]
-- Purpose: Atomically validates a DIAN sales invoice, locks its batched PatientTransactions,
--          and populates RipsTransactions, RipsUsuarios, and RipsServicios in compliance
--          with Minsalud Resolution 948 / FEV-RIPS monetary parity rules.
-- Target: SQL Server 2014+
-- ==========================================================================================
ALTER PROCEDURE [odata].[COLCreateRipsRecord]
    @RipsGuid    NVARCHAR(100)=NULL,
    @InvoiceGuid NVARCHAR(50)=NULL,
    @FacilityId  NVARCHAR(50)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @InvoiceGuid = LTRIM(RTRIM(@InvoiceGuid));
    SET @FacilityId  = LTRIM(RTRIM(@FacilityId));

    DECLARE @EffectiveRipsGuid NVARCHAR(50) = ISNULL(NULLIF(LTRIM(RTRIM(@RipsGuid)), N''), CONVERT(NVARCHAR(50), NEWID()));
    DECLARE @RipsUserGuid      NVARCHAR(50) = CONVERT(NVARCHAR(50), NEWID());
    DECLARE @TranCount         INT          = @@TRANCOUNT;

    DECLARE @InvoiceNumber       NVARCHAR(20),
            @InvoiceIssueDate    DATETIME,
            @InvoiceCopayOrCuota DECIMAL(18, 2) = 0.00,
            @PatientVisit        NVARCHAR(50),
            @PatientId           NVARCHAR(50),
            @ClaimGuid           NVARCHAR(50),
            @IsSelfPay           BIT            = 0;

    DECLARE @VisitLocationId     NVARCHAR(50),
            @CodigoVIDA          NVARCHAR(256) = NULL,
            @SOATRegistryId      NVARCHAR(60)  = NULL,
            @FinalidadTecnologia VARCHAR(5)    = '44';

    DECLARE @CodPrestador          VARCHAR(12),
            @NumDocumentoPrestador NVARCHAR(20),
            @ResolvedCUCON         VARCHAR(64) = NULL;

    -- Active CIE-10 Diagnostic Variables + Deferred CIE-11 Placeholders (NULL under CIE-10 mode)
    DECLARE @ResolvedPrincipalDiagnosis      VARCHAR(10)    = NULL,
            @ResolvedRelatedDiagnosis        VARCHAR(10)    = NULL,
            @ResolvedComplication            VARCHAR(10)    = NULL,
            @ResolvedTipoDiagnostico         VARCHAR(5)     = '01',
            @ResolvedPrincipalDiagnosisCIE11 NVARCHAR(256)  = NULL,
            @ResolvedNomPrincipalCIE11       NVARCHAR(1000) = NULL,
            @ResolvedRelatedDiagnosis1CIE11  NVARCHAR(256)  = NULL,
            @ResolvedNomRelated1CIE11        NVARCHAR(1000) = NULL,
            @ResolvedComplicationCIE11       NVARCHAR(256)  = NULL,
            @ResolvedNomComplicationCIE11    NVARCHAR(1000) = NULL;

    DECLARE @ResolvedPayerType      VARCHAR(5)     = '12',
            @IsSOATPolicyholder     BIT            = 0,
            @ClaimCopay             DECIMAL(18, 2) = 0.00,
            @EffectiveCopayTotal    DECIMAL(18, 2) = 0.00,
            @DefaultConceptoRecaudo VARCHAR(5)     = '05';

    DECLARE @InvoiceServiceLines TABLE (
        LineNumber             INT,
        ServiceTransactionGuid NVARCHAR(50),
        LinkedTransactionGuid  NVARCHAR(50),
        LineType               VARCHAR(30),
        ItemCode               NVARCHAR(50),
        Quantity               DECIMAL(18, 4),
        LineNetAmount          DECIMAL(18, 2),
        DispensingValue        DECIMAL(18, 2),
        FechaPrestacion        DATETIME
    );

    BEGIN TRY
        IF @TranCount = 0
            BEGIN TRANSACTION;
        ELSE
            SAVE TRANSACTION sp_COLCreateRipsRecord;

        -- 1. Read the DIAN sales invoice ('01') header
        SELECT TOP (1)
            @InvoiceNumber       = LEFT(LTRIM(RTRIM(dii.InvoiceNumber)), 20),
            @InvoiceIssueDate    = CAST(dii.IssueDateTime AS DATETIME),
            @InvoiceCopayOrCuota = ROUND(ISNULL(dii.CopayOrCuotaAmount, 0.00), 2),
            @PatientVisit        = LTRIM(RTRIM(dii.PatientVisit)),
            @PatientId           = LTRIM(RTRIM(dii.PatientId)),
            @ClaimGuid           = LTRIM(RTRIM(dii.ClaimGuid))
        FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoices] dii WITH (UPDLOCK, ROWLOCK)
        WHERE dii.InvoiceGuid = @InvoiceGuid
          AND dii.FacilityId = @FacilityId;

        SET @IsSelfPay = CASE WHEN UPPER(@ClaimGuid) = N'PATIENT' THEN 1 ELSE 0 END;

        -- 2. Pull service lines from DianInvoiceLines, joining PatientTransactions for clinical/dispensing metadata
        INSERT INTO @InvoiceServiceLines (
            LineNumber,
            ServiceTransactionGuid,
            LinkedTransactionGuid,
            LineType,
            ItemCode,
            Quantity,
            LineNetAmount,
            DispensingValue,
            FechaPrestacion
        )
        SELECT
            dil.LineNumber,
            COALESCE(NULLIF(LTRIM(RTRIM(dil.TransactionGuid)), N''), dil.InvoiceLineGuid),
            NULLIF(LTRIM(RTRIM(dil.TransactionGuid)), N''),
            ISNULL(NULLIF(LTRIM(RTRIM(dil.LineType)), ''), 'Service'),
            ISNULL(NULLIF(LTRIM(RTRIM(dil.ItemCode)), N''), N'000000'),
            CASE
                WHEN ISNULL(dil.Quantity, 0.0000) > 0.0000 THEN dil.Quantity
                ELSE 1.0000
            END,
            ROUND(CASE WHEN ISNULL(dil.LineNetAmount, 0.00) > 0.00 THEN dil.LineNetAmount ELSE 0.00 END, 2),
            ROUND(CASE WHEN ISNULL(pt.DispensingValue, 0.00) > 0.00 THEN pt.DispensingValue ELSE 0.00 END, 2),
            COALESCE(pt.ExternalProcessedDateTime, pt.DateTimeEntered, @InvoiceIssueDate, SYSDATETIME())
        FROM ClinicalGeniusSupplyChain.[dbo].[DianInvoiceLines] dil
        LEFT JOIN ClinicalGeniusSupplyChain.[dbo].[PatientTransactions] pt
            ON pt.TransactionGuid = dil.TransactionGuid
           AND pt.Facility = @FacilityId
        WHERE dil.InvoiceGuid = @InvoiceGuid;

        -- 3. Resolve Visit Location, Provider REPS/NIT, CIE-10 Diagnoses, PayerType, CUCON, and SOAT RegistroSIRAS
        SELECT TOP (1)
            @VisitLocationId = pv.LocationId,
            @PatientId       = COALESCE(NULLIF(LTRIM(RTRIM(pv.PatientId)), N''), @PatientId)
        FROM ClinicalGeniusEhr.[dbo].[PatientVisits] pv
        WHERE pv.PatientVisitUniqueId = @PatientVisit;

        SELECT TOP (1)
            @CodPrestador          = CAST(LEFT(NULLIF(LTRIM(RTRIM(hsp.NPI)), N''), 12) AS VARCHAR(12)),
            @NumDocumentoPrestador = LEFT(NULLIF(LTRIM(RTRIM(hsp.TaxID)), N''), 20)
        FROM ClinicalGeniusEhr.[dbo].[Hospitals] hsp
        WHERE (hsp.HospitalGuid = @FacilityId OR hsp.AlternateHospitalGuid = @FacilityId)
        ORDER BY
            CASE WHEN @VisitLocationId IS NOT NULL AND hsp.LocationId = @VisitLocationId THEN 1 ELSE 2 END ASC;

        SET @CodPrestador          = ISNULL(@CodPrestador, '110010999901');
        SET @NumDocumentoPrestador = ISNULL(@NumDocumentoPrestador, N'900123456');

        -- Resolve CIE-10 Principal, Related, Complication, and TipoDiagnostico from PatientProblemList
        ;WITH RawVisitProblems AS (
            SELECT
                prob.RecId,
                prob.ProblemDateTimeDocumented,
                UPPER(REPLACE(REPLACE(LTRIM(RTRIM(prob.ProblemCode)), N'.', N''), N' ', N'')) AS StrippedCode,
                CASE
                    WHEN prob.ProblemType IN (N'Complication', N'Complicación', N'Surgical Complication')
                      OR prob.ProblemTypeCode IN (N'COMPLICATION', N'COMP')
                    THEN 'COMPLICATION'
                    ELSE 'CLINICAL'
                END AS RoleBucket,
                CASE
                    WHEN prob.ProblemType IN (N'Principal Diagnosis', N'Diagnóstico Principal', N'Primary Diagnosis') THEN 1
                    WHEN prob.ProblemType IN (N'Discharge Diagnosis', N'Diagnóstico de Egreso') THEN 2
                    WHEN prob.ProblemType IN (N'Final Diagnosis', N'Diagnóstico Final') THEN 3
                    WHEN prob.ProblemType IN (N'Working Diagnosis', N'Diagnóstico de Trabajo') THEN 4
                    WHEN prob.ProblemType IN (N'Admitting Diagnosis', N'Diagnóstico de Ingreso') THEN 5
                    ELSE 6
                END AS PriorityRank,
                CASE
                    WHEN LTRIM(RTRIM(ISNULL(prob.Classification, N''))) IN (N'01', N'02', N'03')
                        THEN CAST(LTRIM(RTRIM(prob.Classification)) AS VARCHAR(5))
                    WHEN LTRIM(RTRIM(ISNULL(prob.ProblemTypeCode, N''))) IN (N'01', N'02', N'03')
                        THEN CAST(LTRIM(RTRIM(prob.ProblemTypeCode)) AS VARCHAR(5))
                    WHEN prob.Classification LIKE N'%Repetid%'
                      OR prob.Classification LIKE N'%Chronic%'
                      OR prob.Classification LIKE N'%Crónic%'
                      OR prob.Classification LIKE N'%Recurrent%'
                        THEN '03'
                    WHEN prob.Classification LIKE N'%Confirm%'
                      OR prob.ProblemType IN (
                          N'Principal Diagnosis', N'Diagnóstico Principal', N'Primary Diagnosis',
                          N'Discharge Diagnosis', N'Diagnóstico de Egreso',
                          N'Final Diagnosis', N'Diagnóstico Final'
                      )
                        THEN '02'
                    ELSE '01'
                END AS DerivedTipoDiagnostico
            FROM ClinicalGeniusEhr.[dbo].[PatientProblemList] prob
            WHERE prob.PatientVisit = @PatientVisit
              AND (
                  prob.ProblemStatus IN (N'Active', N'Activo')
                  OR prob.ProblemStatusCode IN (N'Active', N'A', N'55561003')
              )
              AND NULLIF(LTRIM(RTRIM(prob.ProblemCode)), N'') IS NOT NULL
              AND ISNULL(prob.ProblemCodeSystemName, N'') NOT LIKE N'%11%'
              AND ISNULL(prob.Vocabulary, N'') NOT LIKE N'%11%'
              AND ISNULL(prob.ProblemCodeSystem, N'') NOT LIKE N'%icd11%'
        ),
        NormalizedProblems AS (
            SELECT
                CAST(
                    CASE
                        WHEN LEN(StrippedCode) = 3 THEN StrippedCode + N'X'
                        ELSE LEFT(StrippedCode, 10)
                    END AS VARCHAR(10)
                ) AS NormalizedCIE10,
                RoleBucket,
                PriorityRank,
                DerivedTipoDiagnostico,
                ProblemDateTimeDocumented,
                RecId,
                ROW_NUMBER() OVER (
                    PARTITION BY
                        RoleBucket,
                        CASE WHEN LEN(StrippedCode) = 3 THEN StrippedCode + N'X' ELSE LEFT(StrippedCode, 10) END
                    ORDER BY PriorityRank ASC, ProblemDateTimeDocumented DESC, RecId DESC
                ) AS CodeDupRank
            FROM RawVisitProblems
            WHERE StrippedCode <> N''
        ),
        RankedProblems AS (
            SELECT
                NormalizedCIE10,
                RoleBucket,
                DerivedTipoDiagnostico,
                ROW_NUMBER() OVER (
                    PARTITION BY RoleBucket
                    ORDER BY PriorityRank ASC, ProblemDateTimeDocumented DESC, RecId DESC
                ) AS RoleSeq
            FROM NormalizedProblems
            WHERE CodeDupRank = 1
        )
        SELECT
            @ResolvedPrincipalDiagnosis = MAX(CASE WHEN RoleBucket = 'CLINICAL'     AND RoleSeq = 1 THEN NormalizedCIE10 END),
            @ResolvedTipoDiagnostico    = MAX(CASE WHEN RoleBucket = 'CLINICAL'     AND RoleSeq = 1 THEN DerivedTipoDiagnostico END),
            @ResolvedRelatedDiagnosis   = MAX(CASE WHEN RoleBucket = 'CLINICAL'     AND RoleSeq = 2 THEN NormalizedCIE10 END),
            @ResolvedComplication       = MAX(CASE WHEN RoleBucket = 'COMPLICATION' AND RoleSeq = 1 THEN NormalizedCIE10 END)
        FROM RankedProblems;

        SET @ResolvedPrincipalDiagnosis = ISNULL(@ResolvedPrincipalDiagnosis, 'R69X');
        SET @ResolvedTipoDiagnostico    = ISNULL(@ResolvedTipoDiagnostico, '01');

        -- Resolve PayerType and SIIFA CUCON (Self-Pay 'Patient' maps directly to TipoUsuario '12' Particular)
        IF @IsSelfPay = 1
        BEGIN
            SET @ResolvedPayerType = '12';
            SET @ResolvedCUCON     = NULL;
            SET @ClaimCopay        = 0.00;
        END
        ELSE
        BEGIN
            SELECT TOP (1)
                @ResolvedPayerType = CAST(LEFT(COALESCE(NULLIF(LTRIM(RTRIM(pyr.PayerType)), ''), '01'), 5) AS VARCHAR(5)),
                --@ResolvedCUCON     = CAST(LEFT(LOWER(NULLIF(LTRIM(RTRIM(isc.CUCON)), N'')), 64) AS VARCHAR(64)),
                @ClaimCopay        = ROUND(ISNULL(pyc.Copay, 0.00), 2)
            FROM ClinicalGeniusSupplyChain.[dbo].[PayerClaims] pyc
            LEFT JOIN ClinicalGeniusEhr.[dbo].[PatientPayers] ppy
                ON ppy.PatientPayerGuid = pyc.PayerGuid
            LEFT JOIN ClinicalGeniusSupplyChain.[dbo].[InsurancePlans] isp
                ON isp.PlanGuid = ppy.PayerPlan
            LEFT JOIN ClinicalGeniusSupplyChain.[dbo].[InsuranceContracts] isc
                ON isc.ContractGuid = isp.ContractGuid
            LEFT JOIN ClinicalGeniusSupplyChain.[dbo].[Payers] pyr
                ON pyr.PayerGuid = COALESCE(isc.PayerGuid, isp.PayerGuid)
            WHERE pyc.ClaimGuid = @ClaimGuid
              AND pyc.Facility = @FacilityId;
        END

        SET @IsSOATPolicyholder = CASE WHEN @IsSelfPay = 0 AND @ResolvedPayerType = '10' THEN 1 ELSE 0 END;

        IF @IsSOATPolicyholder = 1
        BEGIN
            SELECT TOP (1)
                @SOATRegistryId = LEFT(NULLIF(LTRIM(RTRIM(acc.RegistroSIRAS)), N''), 60)
            FROM ClinicalGeniusSupplyChain.[dbo].[Accident] acc
            WHERE acc.PatientVisit = @PatientVisit
              AND NULLIF(LTRIM(RTRIM(acc.RegistroSIRAS)), N'') IS NOT NULL
            ORDER BY ISNULL(acc.ModifiedDate, acc.CreatedDate) DESC;
        END

        -- Strictly mirror DianInvoices.CopayOrCuotaAmount for exact FEV-RIPS parity
        SET @EffectiveCopayTotal = @InvoiceCopayOrCuota;
        SET @DefaultConceptoRecaudo = CASE
            WHEN @EffectiveCopayTotal <= 0.00 THEN '05'
            WHEN @ClaimCopay > 0.00 THEN '01'
            ELSE '02'
        END;

        -- 4. Stamp linked PatientTransactions with RIPSBatchId and workflow status
        UPDATE pt
        SET
            pt.RIPSBatchId           = @EffectiveRipsGuid,
            pt.CurrentWorkflowStatus = N'Batched for RIPS'
        FROM ClinicalGeniusSupplyChain.[dbo].[PatientTransactions] pt WITH (UPDLOCK, ROWLOCK)
        INNER JOIN @InvoiceServiceLines isl
            ON isl.LinkedTransactionGuid = pt.TransactionGuid
        WHERE isl.LinkedTransactionGuid IS NOT NULL
          AND pt.Facility = @FacilityId;

        -- 5. Insert RIPS Master Transaction Header (including SIIFA CUCON when applicable)
        INSERT INTO ClinicalGeniusSupplyChain.[dbo].[RipsTransactions] (
            RipsGuid, InvoiceGuid, FacilityId, NumFactura, CodPrestador, NumDocumentoPrestador, CUCON
        )
        VALUES (
            @EffectiveRipsGuid,
            @InvoiceGuid,
            @FacilityId,
            @InvoiceNumber,
            @CodPrestador,
            @NumDocumentoPrestador,
            @ResolvedCUCON
        );

        -- 6. Insert RIPS User Profile (PrimaryIdNumber -> TipoIdentificacion, PtSSN -> NumIdentificacion)
        INSERT INTO ClinicalGeniusSupplyChain.[dbo].[RipsUsuarios] (
            RipsUserGuid, RipsGuid, TipoIdentificacion, NumIdentificacion, TipoUsuario, FechaNacimiento, CodSexo,
            CodMunicipioResidencia, ZonaTerritorioResidencia, CodPaisOrigen, RegistroSIRAS
        )
        SELECT TOP (1)
            @RipsUserGuid,
            @EffectiveRipsGuid,
            CAST(LEFT(COALESCE(NULLIF(LTRIM(RTRIM(ptb.PrimaryIdNumber)), ''), 'CC'), 5) AS VARCHAR(5)),
            LEFT(
                COALESCE(
                    NULLIF(LTRIM(RTRIM(ptb.PtSSN)), ''),
                    NULLIF(LTRIM(RTRIM(ptb.MedicalRecordNumber)), ''),
                    '1001'
                ),
                20
            ),
            @ResolvedPayerType,
            CAST(ISNULL(ptb.PatientDOB, '1900-01-01') AS DATE),
            CASE
                WHEN ptb.PatientSex LIKE 'M%' THEN 'M'
                WHEN ptb.PatientSex LIKE 'F%' THEN 'F'
                ELSE 'I'
            END,
            CAST(LEFT(COALESCE(adx.MunicipalityCode, '11001'), 10) AS VARCHAR(10)),
            COALESCE(adx.ResidencyZone, '01'),
            LEFT(COALESCE(adx.CountryOfOrigin, N'170'), 3),
            CASE
                WHEN @IsSOATPolicyholder = 1 THEN @SOATRegistryId
                ELSE NULL
            END
        FROM ClinicalGeniusEhr.[dbo].[PatientTable] ptb
        OUTER APPLY (
            SELECT TOP (1)
                NULLIF(LTRIM(RTRIM(adr.BarangayCode)), '') AS MunicipalityCode,
                CASE
                    WHEN LEN(LTRIM(RTRIM(ISNULL(adr.CountryCode, N'')))) = 3
                         AND LTRIM(RTRIM(adr.CountryCode)) NOT LIKE N'%[^0-9]%'
                    THEN LTRIM(RTRIM(adr.CountryCode))
                    ELSE NULL
                END AS CountryOfOrigin,
                CASE
                    WHEN LTRIM(RTRIM(adr.County)) IN ('Urbana', 'U', '1', '01') THEN '01'
                    WHEN LTRIM(RTRIM(adr.County)) IN ('Rural', 'R', '2', '02') THEN '02'
                    ELSE '01'
                END AS ResidencyZone
            FROM ClinicalGeniusEhr.[dbo].[PatientAddresses] adr
            WHERE adr.Patientid = ptb.RecordUniqueId
              AND adr.Active = 1
            ORDER BY adr.Selected DESC, adr.BarangayCode DESC
        ) adx
        WHERE ptb.RecordUniqueId = @PatientId;

        -- 7. Insert RipsServicios directly from DianInvoiceLines amounts with two-pass ValorCuota parity
        ;WITH ServiceBase AS (
            SELECT
                isl.LineNumber,
                isl.ServiceTransactionGuid AS TransactionGuid,
                CASE
                    WHEN isl.LineType IN ('Consultation', 'Consulta', 'OutpatientVisit') THEN 'Consultas'
                    WHEN isl.LineType IN ('Surgery', 'Procedure', 'BundleMaster', 'Honorary', 'RoomRights', 'Laboratory', 'Imaging') THEN 'Procedimientos'
                    WHEN isl.LineType = 'Medication' THEN 'Medicamentos'
                    ELSE 'OtrosServicios'
                END AS ServiceCategory,
                LEFT(isl.ItemCode, 20) AS CodServicio,
                ROUND(isl.Quantity, 2) AS RawCantidad,
                isl.LineNetAmount AS LineInclusiveAmount,
                CASE
                    WHEN isl.DispensingValue <= 0.00 THEN 0.00
                    WHEN isl.DispensingValue > isl.LineNetAmount THEN isl.LineNetAmount
                    ELSE isl.DispensingValue
                END AS ValorDispensacion,
                isl.FechaPrestacion,
                CASE
                    WHEN isl.LineType IN ('Consultation', 'Consulta', 'OutpatientVisit', 'Laboratory', 'Imaging') THEN '15'
                    WHEN isl.LineType IN ('Surgery', 'Procedure', 'BundleMaster', 'Honorary', 'RoomRights') THEN '16'
                    ELSE @FinalidadTecnologia
                END AS LineFinalidad
            FROM @InvoiceServiceLines isl
        ),
        ServicePillars AS (
            SELECT
                sb.LineNumber,
                sb.TransactionGuid,
                sb.ServiceCategory,
                sb.CodServicio,
                CASE WHEN sb.RawCantidad > 0.00 THEN sb.RawCantidad ELSE 1.00 END AS Cantidad,
                ROUND(sb.LineInclusiveAmount - sb.ValorDispensacion, 2) AS ValorTotal,
                sb.ValorDispensacion,
                sb.LineInclusiveAmount,
                ISNULL(SUM(ROUND(sb.LineInclusiveAmount - sb.ValorDispensacion, 2)) OVER (), 0.00) AS InvoiceValorTotalSum,
                sb.FechaPrestacion,
                sb.LineFinalidad
            FROM ServiceBase sb
        ),
        CopayWaterfall AS (
            SELECT
                sp.LineNumber,
                sp.TransactionGuid,
                sp.ServiceCategory,
                sp.CodServicio,
                sp.Cantidad,
                sp.ValorTotal,
                sp.ValorDispensacion,
                CASE
                    WHEN @EffectiveCopayTotal <= sp.InvoiceValorTotalSum THEN @EffectiveCopayTotal
                    ELSE sp.InvoiceValorTotalSum
                END AS Pass1Target,
                CASE
                    WHEN @EffectiveCopayTotal > sp.InvoiceValorTotalSum
                        THEN ROUND(@EffectiveCopayTotal - sp.InvoiceValorTotalSum, 2)
                    ELSE 0.00
                END AS Pass2Target,
                ISNULL(
                    SUM(sp.ValorTotal) OVER (
                        ORDER BY sp.ValorTotal DESC, sp.LineInclusiveAmount DESC, sp.LineNumber ASC
                        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
                    ),
                    0.00
                ) AS PriorValorTotal,
                ISNULL(
                    SUM(sp.ValorDispensacion) OVER (
                        ORDER BY sp.ValorTotal DESC, sp.LineInclusiveAmount DESC, sp.LineNumber ASC
                        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
                    ),
                    0.00
                ) AS PriorDispensacion,
                sp.FechaPrestacion,
                sp.LineFinalidad
            FROM ServicePillars sp
        ),
        FinalServices AS (
            SELECT
                cw.LineNumber,
                cw.TransactionGuid,
                cw.ServiceCategory,
                cw.CodServicio,
                cw.Cantidad,
                ROUND(cw.ValorTotal / cw.Cantidad, 2) AS ValorUnitario,
                cw.ValorTotal,
                cw.ValorDispensacion,
                ROUND(
                    (CASE
                        WHEN cw.Pass1Target <= 0.00 OR cw.Pass1Target <= cw.PriorValorTotal THEN 0.00
                        WHEN (cw.Pass1Target - cw.PriorValorTotal) <= cw.ValorTotal
                            THEN ROUND(cw.Pass1Target - cw.PriorValorTotal, 2)
                        ELSE cw.ValorTotal
                    END)
                    +
                    (CASE
                        WHEN cw.Pass2Target <= 0.00 OR cw.Pass2Target <= cw.PriorDispensacion THEN 0.00
                        WHEN (cw.Pass2Target - cw.PriorDispensacion) <= cw.ValorDispensacion
                            THEN ROUND(cw.Pass2Target - cw.PriorDispensacion, 2)
                        ELSE cw.ValorDispensacion
                    END),
                    2
                ) AS ValorCuota,
                cw.FechaPrestacion,
                cw.LineFinalidad
            FROM CopayWaterfall cw
        )
        INSERT INTO ClinicalGeniusSupplyChain.[dbo].[RipsServicios] (
            RipsGuid, RipsUserGuid, TransactionGuid, ServiceCategory, CodServicio, Cantidad,
            ValorUnitario, ValorTotal, ValorDispensacion, ConceptoRecaudo, ValorCuota, FechaPrestacion,
            DiagnosticoPrincipal, DiagnosticoPrincipalCIE11, NomDiagnosticoPrincipalCIE11,
            DiagnosticoRelacionado, DiagnosticoRelacionado1CIE11, NomDiagnosticoRelacionado1CIE11,
            Complicacion, ComplicacionCIE11, NomComplicacionCIE11,
            FinalidadTecnologia, TipoDiagnostico, CodigoVIDA
        )
        SELECT
            @EffectiveRipsGuid,
            @RipsUserGuid,
            fs.TransactionGuid,
            fs.ServiceCategory,
            fs.CodServicio,
            fs.Cantidad,
            fs.ValorUnitario,
            fs.ValorTotal,
            fs.ValorDispensacion,
            CASE WHEN fs.ValorCuota > 0.00 THEN @DefaultConceptoRecaudo ELSE '05' END AS ConceptoRecaudo,
            fs.ValorCuota,
            fs.FechaPrestacion,
            @ResolvedPrincipalDiagnosis,
            @ResolvedPrincipalDiagnosisCIE11,
            @ResolvedNomPrincipalCIE11,
            @ResolvedRelatedDiagnosis,
            @ResolvedRelatedDiagnosis1CIE11,
            @ResolvedNomRelated1CIE11,
            @ResolvedComplication,
            @ResolvedComplicationCIE11,
            @ResolvedNomComplicationCIE11,
            fs.LineFinalidad,
            @ResolvedTipoDiagnostico,
            @CodigoVIDA
        FROM FinalServices fs;

        IF @TranCount = 0
            COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @TranCount = 0 AND XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        ELSE IF @TranCount > 0 AND XACT_STATE() = 1
            ROLLBACK TRANSACTION sp_COLCreateRipsRecord;

        THROW;
    END CATCH;
END;
GO
