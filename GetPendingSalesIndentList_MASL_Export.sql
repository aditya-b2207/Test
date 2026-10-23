SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.GetPendingSalesIndentList_MASL_Export
    @CompanyCode BIGINT,
    @UserCode NVARCHAR(50),
    @RoleId INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        o.CreateOrderNumber,
        o.CartId,
        o.CustomerName,
        o.DateOfPurchase,
        o.Total_Price,
        o.TMApproval,
        o.RMApproval,
        o.Approve_From_C_AND_F,
        o.Approve_From_Plant,
        o.NSM_Approval,
        o.BHM_Approval,
        i.CartItemId AS ExportCartItemId,
        i.SrNo,
        i.Material_Description,
        i.Quantity,
        i.Rate
    FROM dbo.TB_Create_Dealer_Order AS o
    LEFT JOIN dbo.TB_Cart_Items AS i
        ON i.CompanyCode = o.CompanyCode
       AND i.CartId = o.CartId
    WHERE o.CompanyCode = @CompanyCode
      AND o.SONumber IS NULL
      AND (
          o.OrderRejectStatus = 0
          OR o.OrderRejectStatus IS NULL
      )
      AND (
          (@RoleId = 1 AND o.UserCode = @UserCode)

          OR (
              @RoleId IN (2, 3, 4)
              AND (
                  o.RepManCode = @UserCode
                  OR o.SecondApprovalUserCode = @UserCode
                  OR o.ZSMCode = @UserCode
              )
          )

          OR @RoleId IN (5, 6, 7, 8, 9)
      )
    ORDER BY
        o.CreateOrderNumber DESC,
        o.CartId DESC,
        i.SrNo,
        i.CartItemId
    OPTION (RECOMPILE);
END;
GO