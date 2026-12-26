USE [SalesOrderUAT];
GO
-- READ ONLY: check the tracking table and last credit events.
SELECT name FROM sys.tables
WHERE name IN (N'TB_MSAL_IndentCreditAudit1070', N'TB_CreditLimitOfDealer', N'TB_MSAL_Indent');

SELECT TOP (20)
    A.CreditAuditId, A.IndentId, A.CustomerCode, A.MovementType,
    A.Amount, A.AvailableCreditBefore, A.AvailableCreditAfter,
    A.PerformedByUserCode, A.PerformedAt, I.IndentStatus
FROM dbo.TB_MSAL_IndentCreditAudit1070 AS A
LEFT JOIN dbo.TB_MSAL_Indent AS I ON I.IndentId = A.IndentId AND I.CompanyCode = 1070
WHERE A.CompanyCode = 1070
ORDER BY A.CreditAuditId DESC;

-- Both active and rejected indents: at most one row per movement per indent.
SELECT A.IndentId, A.MovementType, COUNT(*) AS DuplicateCount
FROM dbo.TB_MSAL_IndentCreditAudit1070 AS A
WHERE A.CompanyCode = 1070
GROUP BY A.IndentId, A.MovementType
HAVING COUNT(*) > 1;

-- A REFUND must correspond to a DEBIT.
SELECT R.IndentId
FROM dbo.TB_MSAL_IndentCreditAudit1070 AS R
WHERE R.CompanyCode = 1070 AND R.MovementType = N'REFUND'
  AND NOT EXISTS
  (
      SELECT 1
      FROM dbo.TB_MSAL_IndentCreditAudit1070 AS D
      WHERE D.IndentId = R.IndentId AND D.CompanyCode = R.CompanyCode
        AND D.MovementType = N'DEBIT'
  );

-- Use actual customer code from testing.
DECLARE @CustomerCode NVARCHAR(50) = N'AGSBB9378';
SELECT
    CR.SalesOrganisation, CR.Dist_Channel, CR.Division, CR.CustomerCode,
    CR.CreditLimit, CR.AvailableCreditLimit, CR.CreditExposure
FROM dbo.TB_CreditLimitOfDealer AS CR
WHERE CR.CustomerCode = @CustomerCode;

SELECT TOP (20)
    I.IndentId, I.CustomerCode, I.IndentStatus, I.OrderTotal,
    A.MovementType, A.Amount, A.AvailableCreditBefore, A.AvailableCreditAfter
FROM dbo.TB_MSAL_Indent AS I
LEFT JOIN dbo.TB_MSAL_IndentCreditAudit1070 AS A ON A.IndentId = I.IndentId
WHERE I.CompanyCode = 1070 AND I.CustomerCode = @CustomerCode
ORDER BY I.IndentId DESC, A.CreditAuditId DESC;
GO
