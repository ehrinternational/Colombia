CREATE TABLE ClinicalGeniusSupplyChain.[dbo].[DianNumberingResolutions] (
    [ResolutionGuid]      NVARCHAR(50) NULL,
    [FacilityId]          NVARCHAR(50)  NULL,
    [DocumentType]        VARCHAR(5)    NULL,
    [Prefix]              NVARCHAR(5)   NULL,
    [ResolutionNumber]    NVARCHAR(50)  NULL,
    [RangeFrom]           BIGINT        NULL,
    [RangeTo]             BIGINT        NULL,
    [LastUsedNumber]      BIGINT        NULL,
    [ValidFrom]           DATE          NULL,
    [ValidTo]             DATE          NULL,
    [TechnicalKey]        NVARCHAR(128) NULL,
    [Environment]         VARCHAR(10)    DEFAULT ('Prod'),
    [Description]         NVARCHAR(200) NULL,
    [IsDefault]           BIT            DEFAULT (0),
    [Active]              BIT            DEFAULT (1),
    [DateTimeEntered]     DATETIME       DEFAULT (GETDATE()),
    [DateTimeLastUpdated] DATETIME       DEFAULT (GETDATE()),
    [LastUpdatedBy]       NVARCHAR(100) NULL
);
GO

CREATE NONCLUSTERED INDEX [IX_DianNumberingResolutions_Facility_DocType]
    ON [dbo].[DianNumberingResolutions] ([FacilityId] ASC, [DocumentType] ASC, [Active] DESC, [Prefix] ASC);
GO