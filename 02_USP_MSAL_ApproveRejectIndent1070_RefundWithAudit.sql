USE [SalesOrderUAT];
GO

-- WARNING: These procedures directly update the locally stored SAP-synced
-- TB_CreditLimitOfDealer.AvailableCreditLimit. SAP refreshes can overwrite this change.
-- Deploy 00 (separate credit tracking table) before this script.
USE [SalesOrderUAT];
GO

/*
  MSAL 1070: single, atomic APPROVE/REJECT decision, without altering 1049 procedures.
  TM (RoleId=2), RM (RoleId=3), Commercial (RoleId=9) verified using dbo.Users.
  Customer visibility uses the same 3-hop Users.RepManCode mapping as GetIndentList1070.
  IMPORTANT: verify that Commercial/PCH users are actually mapped by that hierarchy.
  No SAP Sales Order is generated here. Only existing TB_MSAL_Indent is modified.
  One decision per indent; header fields are the decision audit (who/role/when/reason).
*/
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.USP_MSAL_ApproveRejectIndent1070
    @IndentId BIGINT,
    @ActorUserCode NVARCHAR(50),
    @Action NVARCHAR(10),
    @RejectionReason NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @CompanyCode BIGINT = 1070;
    DECLARE @ActorRoleId INT;
    DECLARE @ActorRole NVARCHAR(20);
    DECLARE @CustomerCode NVARCHAR(50);
    DECLARE @CurrentStatus NVARCHAR(20);
    DECLARE @SOStatus NVARCHAR(20);
    DECLARE @OrderTotal DECIMAL(19,2);
    DECLARE @DebitedAmount DECIMAL(18,2);
    DECLARE @RefundAlreadyRecorded BIT = 0;
    DECLARE @SalesOrg NVARCHAR(10);
    DECLARE @DistChannel NVARCHAR(10);
    DECLARE @Division NVARCHAR(10);
    DECLARE @Now DATETIME2(3);
    DECLARE @CreditLockResult INT;
    DECLARE @CreditLockResource NVARCHAR(255);

    SET @ActorUserCode = NULLIF(LTRIM(RTRIM(@ActorUserCode)), N'');
    SET @Action = UPPER(NULLIF(LTRIM(RTRIM(@Action)), N''));
    SET @RejectionReason = NULLIF(LTRIM(RTRIM(@RejectionReason)), N'');

    IF @IndentId IS NULL OR @IndentId <= 0 OR @ActorUserCode IS NULL
        THROW 51003, 'IndentId and ActorUserCode are required.', 1;

    IF @Action IS NULL OR @Action NOT IN (N'APPROVE', N'REJECT')
        THROW 51003, 'Action must be APPROVE or REJECT.', 1;

    IF @Action = N'REJECT' AND @RejectionReason IS NULL
        THROW 51003, 'RejectionReason is mandatory for REJECT.', 1;

    IF @Action = N'APPROVE' AND @RejectionReason IS NOT NULL
        THROW 51003, 'RejectionReason must be empty for APPROVE.', 1;

    SELECT TOP (1) @ActorRoleId = U.RoleId
    FROM dbo.Users AS U
    WHERE U.CompanyCode = @CompanyCode
      AND U.UserCode = @ActorUserCode
      AND U.IsActive = 1;

    IF @ActorRoleId IS NULL OR @ActorRoleId NOT IN (2, 3, 9)
        THROW 51001, 'Only active TM, RM or Commercial users can make indent decisions.', 1;

    SET @ActorRole = CASE @ActorRoleId
        WHEN 2 THEN N'TM'
        WHEN 3 THEN N'RM'
        WHEN 9 THEN N'COMMERCIAL'
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Lock the indent row: concurrent decisions for the same indent serialize.
        SELECT
            @CustomerCode = I.CustomerCode,
            @CurrentStatus = I.IndentStatus,
            @SOStatus = I.SOStatus,
            @OrderTotal = I.OrderTotal,
            @SalesOrg = I.SalesOrganisation,
            @DistChannel = I.DistChannel,
            @Division = I.Division
        FROM dbo.TB_MSAL_Indent AS I WITH (UPDLOCK, HOLDLOCK)
        WHERE I.IndentId = @IndentId
          AND I.CompanyCode = @CompanyCode;

        IF @CustomerCode IS NULL
            THROW 51011, 'Indent not found for CompanyCode 1070.', 1;

        IF @CurrentStatus <> N'PENDING'
            THROW 51012, 'Indent already approved or rejected.', 1;

        IF @SOStatus <> N'NOT_CREATED'
            THROW 51012, 'Indent cannot be decided because SAP processing already started.', 1;

        -- Serialize the refund with new order reservations for this customer.
        IF @Action = N'REJECT'
        BEGIN
            SET @CreditLockResource = N'MSALCart1070:' + @CustomerCode;
            EXEC @CreditLockResult = sys.sp_getapplock
                @Resource = @CreditLockResource,
                @LockMode = N'Exclusive',
                @LockOwner = N'Transaction',
                @LockTimeout = 10000;
            IF @CreditLockResult < 0
                THROW 51018, 'Customer credit is busy; please retry.', 1;
        END;

        -- Do not trust a frontend-supplied role or customer code.
        -- Exactly the visibility scope used in GetIndentList1070, with actual RoleId check above.
        IF NOT EXISTS
        (
            SELECT 1
            FROM dbo.Users AS CU
            LEFT JOIN dbo.Users AS TM
              ON TM.CompanyCode = CU.CompanyCode
             AND TM.UserCode = CU.RepManCode
             AND TM.IsActive = 1
            LEFT JOIN dbo.Users AS RM
              ON RM.CompanyCode = TM.CompanyCode
             AND RM.UserCode = TM.RepManCode
             AND RM.IsActive = 1
            WHERE CU.CompanyCode = @CompanyCode
              AND CU.UserCode = @CustomerCode
              AND CU.IsActive = 1
              AND @ActorUserCode IN (CU.RepManCode, TM.RepManCode, RM.RepManCode)
        )
            THROW 51001, 'Indent customer is outside the approver hierarchy.', 1;

        SET @Now = SYSUTCDATETIME();

        UPDATE dbo.TB_MSAL_Indent
        SET
            IndentStatus = CASE WHEN @Action = N'APPROVE' THEN N'APPROVED' ELSE N'REJECTED' END,
            ApprovedByUserCode = CASE WHEN @Action = N'APPROVE' THEN @ActorUserCode ELSE NULL END,
            ApprovedByRole = CASE WHEN @Action = N'APPROVE' THEN @ActorRole ELSE NULL END,
            ApprovedAt = CASE WHEN @Action = N'APPROVE' THEN @Now ELSE NULL END,
            RejectedByUserCode = CASE WHEN @Action = N'REJECT' THEN @ActorUserCode ELSE NULL END,
            RejectedAt = CASE WHEN @Action = N'REJECT' THEN @Now ELSE NULL END,
            RejectionReason = CASE WHEN @Action = N'REJECT' THEN @RejectionReason ELSE NULL END,
            UpdatedByUserCode = @ActorUserCode,
            UpdatedAt = @Now
        WHERE CompanyCode = @CompanyCode
          AND IndentId = @IndentId
          AND IndentStatus = N'PENDING'
          AND SOStatus = N'NOT_CREATED';

        IF @@ROWCOUNT <> 1
            THROW 51012, 'Indent decision conflicted with another request.', 1;

        -- APPROVE does not change credit: it was deducted on submission.
        -- REJECT reverses the DEBIT, but only when the separate audit table
        -- proves this exact indent was debited by the new system.
        -- Legacy PENDING indents without a DEBIT audit can still be rejected
        -- but do not receive an unearned credit increase.
        IF @Action = N'REJECT'
        BEGIN
            SELECT @DebitedAmount = A.Amount
            FROM dbo.TB_MSAL_IndentCreditAudit1070 AS A WITH (UPDLOCK, HOLDLOCK)
            WHERE A.CompanyCode = @CompanyCode
              AND A.IndentId = @IndentId
              AND A.CustomerCode = @CustomerCode
              AND A.MovementType = N'DEBIT';

            IF EXISTS
            (
                SELECT 1
                FROM dbo.TB_MSAL_IndentCreditAudit1070 AS A WITH (UPDLOCK, HOLDLOCK)
                WHERE A.CompanyCode = @CompanyCode
                  AND A.IndentId = @IndentId
                  AND A.MovementType = N'REFUND'
            )
                THROW 51048, 'Credit for this indent was already refunded.', 1;

            IF @DebitedAmount IS NOT NULL
            BEGIN
                IF @OrderTotal IS NULL OR @OrderTotal <= 0
                   OR @OrderTotal <> @DebitedAmount
                    THROW 51048, 'Indent amount differs from debit audit; rejection rolled back.', 1;

                DECLARE @CreditRefundMovement TABLE
                (
                    BalanceBefore DECIMAL(18,2) NOT NULL,
                    BalanceAfter DECIMAL(18,2) NOT NULL
                );

                UPDATE CR
                    SET CR.AvailableCreditLimit =
                        CR.AvailableCreditLimit + @DebitedAmount
                    OUTPUT deleted.AvailableCreditLimit,
                           inserted.AvailableCreditLimit
                    INTO @CreditRefundMovement (BalanceBefore, BalanceAfter)
                FROM dbo.TB_CreditLimitOfDealer AS CR WITH (UPDLOCK, HOLDLOCK)
                WHERE CR.CustomerCode = @CustomerCode
                  AND LTRIM(RTRIM(CR.SalesOrganisation)) = @SalesOrg
                  AND ISNULL(NULLIF(LTRIM(RTRIM(CR.Dist_Channel)), N''), N'')
                      = ISNULL(@DistChannel, N'')
                  AND ISNULL(NULLIF(LTRIM(RTRIM(CR.Division)), N''), N'')
                      = ISNULL(@Division, N'')
                  AND CR.AvailableCreditLimit IS NOT NULL;

                IF @@ROWCOUNT <> 1
                    THROW 51047,
                        'Exactly one non-NULL dealer credit row must match; rejection rolled back.',
                        1;

                INSERT INTO dbo.TB_MSAL_IndentCreditAudit1070
                (
                    CompanyCode, IndentId, CustomerCode, SalesOrganisation,
                    Dist_Channel, Division, MovementType, Amount,
                    AvailableCreditBefore, AvailableCreditAfter,
                    PerformedByUserCode, PerformedAt
                )
                SELECT
                    @CompanyCode, @IndentId, @CustomerCode, @SalesOrg,
                    @DistChannel, @Division, N'REFUND', @DebitedAmount,
                    R.BalanceBefore, R.BalanceAfter,
                    @ActorUserCode, @Now
                FROM @CreditRefundMovement AS R;

                IF @@ROWCOUNT <> 1
                    THROW 51048, 'Credit refund tracking row was not recorded; rejection rolled back.', 1;
            END;
        END;

        SELECT
            CAST(200 AS INT) AS StatusCode,
            @Action AS DecisionAction,
            I.IndentId,
            I.IndentNumber,
            I.CompanyCode,
            I.CustomerCode,
            @CurrentStatus AS PreviousStatus,
            I.IndentStatus,
            @ActorUserCode AS DecidedByUserCode,
            @ActorRole AS DecidedByRole,
            @Now AS DecidedAt,
            I.RejectionReason,
            I.SOStatus,
            I.SONumber,
            CASE WHEN @Action = N'APPROVE'
                THEN N'Indent approved successfully.'
                ELSE N'Indent rejected successfully.' END AS Message
        FROM dbo.TB_MSAL_Indent AS I
        WHERE I.IndentId = @IndentId AND I.CompanyCode = @CompanyCode;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
