USE [SalesOrderUAT];
GO

-- Crop Care (1070): Audit ONLY. Actual credit is changed exclusively in
-- dbo.TB_CreditLimitOfDealer.AvailableCreditLimit by the transactional SPs.
-- One DEBIT and at most one REFUND for any IndentId.
IF OBJECT_ID(N'dbo.TB_MSAL_IndentCreditAudit1070', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TB_MSAL_IndentCreditAudit1070
    (
        CreditAuditId BIGINT IDENTITY(1,1) NOT NULL
            CONSTRAINT PK_MSAL_IndentCreditAudit1070 PRIMARY KEY,
        CompanyCode BIGINT NOT NULL,
        IndentId BIGINT NOT NULL,
        CustomerCode NVARCHAR(50) NOT NULL,
        SalesOrganisation NVARCHAR(5) NOT NULL,
        Dist_Channel NVARCHAR(10) NULL,
        Division NVARCHAR(10) NULL,
        MovementType NVARCHAR(10) NOT NULL,
        Amount DECIMAL(18,2) NOT NULL,
        AvailableCreditBefore DECIMAL(18,2) NULL,
        AvailableCreditAfter DECIMAL(18,2) NULL,
        PerformedByUserCode NVARCHAR(50) NOT NULL,
        PerformedAt DATETIME2(3) NOT NULL
            CONSTRAINT DF_MSAL_IndentCreditAudit1070_PerformedAt
                DEFAULT SYSUTCDATETIME(),
        CONSTRAINT CK_MSAL_IndentCreditAudit1070_Company
            CHECK (CompanyCode = 1070),
        CONSTRAINT CK_MSAL_IndentCreditAudit1070_Movement
            CHECK (MovementType IN (N'DEBIT', N'REFUND')),
        CONSTRAINT CK_MSAL_IndentCreditAudit1070_Amount
            CHECK (Amount > 0),
        CONSTRAINT UQ_MSAL_IndentCreditAudit1070_IndentMovement
            UNIQUE (IndentId, MovementType)
    );
END;
GO

IF NOT EXISTS (
    SELECT 1 FROM sys.indexes
    WHERE object_id = OBJECT_ID(N'dbo.TB_MSAL_IndentCreditAudit1070')
      AND name = N'IX_MSAL_IndentCreditAudit1070_CustomerDate'
)
BEGIN
    CREATE INDEX IX_MSAL_IndentCreditAudit1070_CustomerDate
    ON dbo.TB_MSAL_IndentCreditAudit1070
       (CompanyCode, CustomerCode, PerformedAt DESC)
    INCLUDE (IndentId, MovementType, Amount);
END;
GO

-- If the PREVIOUS direct-debit package was already installed and added
-- CreditDeductedAt / CreditRefundedAt to TB_MSAL_Indent, leave them as-is.
-- These new procedures will no longer read or write them.
-- Do NOT drop them automatically: historical data may need migration.
