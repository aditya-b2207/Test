/*
  MSAL 1070 SO Creation — ADDITIVE deployment only.
  Tables TB_MSAL_Indent / TB_MSAL_IndentItems already exist in TBs.sql.
  These are new procedures and do not alter MASL 1049 objects or SAP DTOs.

  Run in the target database after review; no live database was accessed.
*/
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.USP_MSAL_GetSapOrderData1070
    @IndentId BIGINT,
    @ActorUserCode NVARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;
    SET @ActorUserCode = NULLIF(LTRIM(RTRIM(@ActorUserCode)), N'');
    IF @IndentId IS NULL OR @IndentId <= 0 OR @ActorUserCode IS NULL
        THROW 51003, 'Valid indent and actor are required.', 1;

    IF NOT EXISTS
    (
        SELECT 1
        FROM dbo.Users AS Actor
        JOIN dbo.TB_MSAL_Indent AS I
          ON I.IndentId = @IndentId AND I.CompanyCode = 1070
        JOIN dbo.Users AS CU
          ON CU.CompanyCode = 1070 AND CU.UserCode = I.CustomerCode AND CU.IsActive = 1
        LEFT JOIN dbo.Users AS TM
          ON TM.CompanyCode = CU.CompanyCode AND TM.UserCode = CU.RepManCode AND TM.IsActive = 1
        LEFT JOIN dbo.Users AS RM
          ON RM.CompanyCode = TM.CompanyCode AND RM.UserCode = TM.RepManCode AND RM.IsActive = 1
        WHERE Actor.UserCode = @ActorUserCode
          AND Actor.CompanyCode = 1070 AND Actor.IsActive = 1
          AND Actor.RoleId IN (2,3,4) -- TM, RM, PCH
          AND @ActorUserCode IN (CU.RepManCode, TM.RepManCode, RM.RepManCode)
    )
        THROW 51001, 'Actor cannot create SO for this customer.', 1;

    IF NOT EXISTS (SELECT 1 FROM dbo.TB_MSAL_Indent WHERE IndentId = @IndentId AND CompanyCode = 1070)
        THROW 51011, 'MSAL indent not found.', 1;

    IF NOT EXISTS
    (
        SELECT 1 FROM dbo.TB_MSAL_Indent
        WHERE IndentId = @IndentId AND CompanyCode = 1070
          AND IndentStatus = N'APPROVED'
          AND ApprovedByUserCode IS NOT NULL AND ApprovedAt IS NOT NULL
          AND SOStatus IN (N'NOT_CREATED', N'PROCESSING')
          AND SONumber IS NULL
    )
        THROW 51012, 'Indent is not eligible to build SAP SO.', 1;

    IF NOT EXISTS (SELECT 1 FROM dbo.TB_MSAL_IndentItems WHERE IndentId = @IndentId)
        THROW 51003, 'The approved indent has no saved items.', 1;

    -- Result #1: header snapshot from 1070-specific table.
    SELECT
        I.InvoiceType AS OrderType,
        I.SalesOrganisation,
        I.CompanyCode,
        I.DistChannel,
        I.Division,
        I.CustomerCode,
        I.IndentNumber AS CreateOrderNumber,
        I.SubmittedAt AS DateOfPurchase,
        I.CartId,
        I.Plant
    FROM dbo.TB_MSAL_Indent AS I
    WHERE I.IndentId = @IndentId AND I.CompanyCode = 1070;

    -- Result #2: immutable indent-item snapshot, not the current cart/master.
    -- Rate and quantity are deliberately NOT converted in SQL.
    SELECT
        II.IndentItemId,
        II.MaterialCode,
        II.MaterialDescription,
        II.EquivalentQuantity,
        II.SAPBaseUOM,
        II.ConditionAmount,
        II.PricingUnit,
        II.PricingUOM,
        II.LineAmount
    FROM dbo.TB_MSAL_IndentItems AS II
    WHERE II.IndentId = @IndentId
    ORDER BY II.IndentItemId;
END;
GO

CREATE OR ALTER PROCEDURE dbo.USP_MSAL_BeginSO1070
    @IndentId BIGINT,
    @ActorUserCode NVARCHAR(50)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @ActorUserCode = NULLIF(LTRIM(RTRIM(@ActorUserCode)), N'');
    IF @IndentId IS NULL OR @IndentId <= 0 OR @ActorUserCode IS NULL
        THROW 51003, 'Valid indent and actor are required.', 1;

    -- Never accept role, company or customer code supplied by the request.
    IF NOT EXISTS
    (
        SELECT 1
        FROM dbo.Users AS Actor
        JOIN dbo.TB_MSAL_Indent AS I
          ON I.IndentId = @IndentId AND I.CompanyCode = 1070
        JOIN dbo.Users AS CU
          ON CU.CompanyCode = 1070 AND CU.UserCode = I.CustomerCode AND CU.IsActive = 1
        LEFT JOIN dbo.Users AS TM
          ON TM.CompanyCode = CU.CompanyCode AND TM.UserCode = CU.RepManCode AND TM.IsActive = 1
        LEFT JOIN dbo.Users AS RM
          ON RM.CompanyCode = TM.CompanyCode AND RM.UserCode = TM.RepManCode AND RM.IsActive = 1
        WHERE Actor.UserCode = @ActorUserCode
          AND Actor.CompanyCode = 1070 AND Actor.IsActive = 1
          AND Actor.RoleId IN (2,3,4)
          AND @ActorUserCode IN (CU.RepManCode, TM.RepManCode, RM.RepManCode)
    )
        THROW 51001, 'Actor cannot create SO for this customer.', 1;

    IF NOT EXISTS (SELECT 1 FROM dbo.TB_MSAL_Indent WHERE IndentId = @IndentId AND CompanyCode = 1070)
        THROW 51011, 'MSAL indent not found.', 1;

    BEGIN TRANSACTION;
    -- One atomic conditional UPDATE: two requests cannot both win.
    UPDATE dbo.TB_MSAL_Indent WITH (UPDLOCK)
       SET SOStatus = N'PROCESSING',
           SOErrorMessage = NULL,
           UpdatedByUserCode = @ActorUserCode,
           UpdatedAt = SYSUTCDATETIME()
     WHERE CompanyCode = 1070
       AND IndentId = @IndentId
       AND IndentStatus = N'APPROVED'
       AND ApprovedByUserCode IS NOT NULL
       AND ApprovedByRole IS NOT NULL
       AND ApprovedAt IS NOT NULL
       AND SOStatus = N'NOT_CREATED'
       AND SONumber IS NULL
       AND EXISTS (SELECT 1 FROM dbo.TB_MSAL_IndentItems AS II WHERE II.IndentId = @IndentId);

    IF @@ROWCOUNT <> 1
    BEGIN
        ROLLBACK TRANSACTION;
        THROW 51012, 'SO already started, already created or indent is not approved.', 1;
    END;
    COMMIT TRANSACTION;
END;
GO

CREATE OR ALTER PROCEDURE dbo.USP_MSAL_CompleteSO1070
    @IndentId BIGINT,
    @ActorUserCode NVARCHAR(50),
    @ResultStatus NVARCHAR(20),
    @SONumber NVARCHAR(50) = NULL,
    @Message NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @ActorUserCode = NULLIF(LTRIM(RTRIM(@ActorUserCode)), N'');
    SET @ResultStatus = UPPER(NULLIF(LTRIM(RTRIM(@ResultStatus)), N''));
    SET @SONumber = NULLIF(LTRIM(RTRIM(@SONumber)), N'');

    IF @IndentId IS NULL OR @IndentId <= 0 OR @ActorUserCode IS NULL
        THROW 51003, 'Valid indent and actor are required.', 1;
    IF @ResultStatus NOT IN (N'CREATED', N'FAILED') OR @ResultStatus IS NULL
        THROW 51003, 'Result must be CREATED or FAILED.', 1;
    IF (@ResultStatus = N'CREATED' AND @SONumber IS NULL)
       OR (@ResultStatus = N'FAILED' AND @SONumber IS NOT NULL)
        THROW 51003, 'SO number is mandatory for CREATED and forbidden for FAILED.', 1;

    UPDATE dbo.TB_MSAL_Indent WITH (UPDLOCK)
       SET SOStatus = @ResultStatus,
           SONumber = CASE WHEN @ResultStatus = N'CREATED' THEN @SONumber ELSE NULL END,
           SOGeneratedAt = CASE WHEN @ResultStatus = N'CREATED' THEN SYSUTCDATETIME() ELSE NULL END,
           SOErrorMessage = CASE WHEN @ResultStatus = N'FAILED' THEN COALESCE(@Message, N'SAP returned no SO number.') ELSE NULL END,
           UpdatedAt = SYSUTCDATETIME(),
           UpdatedByUserCode = @ActorUserCode
     WHERE CompanyCode = 1070
       AND IndentId = @IndentId
       AND IndentStatus = N'APPROVED'
       AND SOStatus = N'PROCESSING'
       AND SONumber IS NULL
       AND UpdatedByUserCode = @ActorUserCode;
    IF @@ROWCOUNT <> 1
        THROW 51012, 'Could not complete the SO transition; check the existing SO status.', 1;
END;
GO
