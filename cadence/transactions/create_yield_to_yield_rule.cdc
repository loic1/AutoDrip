import "AutoDrip"
import "AutoDripConnectors"
import "FlowYieldVaults"
import "FlowYieldVaultsClosedBeta"
import "FungibleToken"
import "FlowToken"
import "DeFiActions"

/// Create a YieldVault → YieldVault rebalancing rule
///
/// This automatically transfers tokens between two yield vaults on a schedule.
/// Supports two modes:
/// 1. Fixed Amount: Set transferAmount to move a specific amount each time
/// 2. Surplus Only: Set transferAmount to nil to move everything above minBalance
///
/// Perfect for:
/// - Rebalancing between yield strategies
/// - Harvesting yield from one vault to another
/// - Automated portfolio management
///
/// @param sourceYieldVaultID - ID of the source yield vault
/// @param sinkYieldVaultID - ID of the destination yield vault
/// @param transferAmount - Fixed amount per execution, or nil for "transfer all surplus"
/// @param minBalance - Minimum balance to keep in source vault (used in surplus mode)
/// @param interval - Seconds between executions (e.g., 2592000 = monthly)
/// @param executions - Number of times to execute
///
transaction(
    sourceYieldVaultID: UInt64,
    sinkYieldVaultID: UInt64,
    transferAmount: UFix64?,
    minBalance: UFix64,
    interval: UFix64,
    executions: UInt64
) {
    let manager: &AutoDrip.Manager
    let ruleID: UInt64

    prepare(signer: auth(Storage, Capabilities) &Account) {
        self.manager = signer.storage.borrow<&AutoDrip.Manager>(from: AutoDrip.ManagerStoragePath)
            ?? panic("Could not borrow AutoDrip Manager. Please run setup_autodrip.cdc first.")

        // 1. Source: Yield Vault
        let sourceYvManagerCap = signer.capabilities.storage.issue<auth(FungibleToken.Withdraw) &FlowYieldVaults.YieldVaultManager>(FlowYieldVaults.YieldVaultManagerStoragePath)
        let source = AutoDripConnectors.YieldVaultSource(
            yieldVaultManager: sourceYvManagerCap,
            yieldVaultID: sourceYieldVaultID,
            minimumBalance: minBalance,
            tokenType: Type<@FlowToken.Vault>(),
            uniqueID: nil
        )

        // 2. Sink: Yield Vault
        let sinkYvManagerCap = signer.capabilities.storage.issue<&FlowYieldVaults.YieldVaultManager>(FlowYieldVaults.YieldVaultManagerStoragePath)
        let betaBadgeCap = signer.capabilities.storage.issue<auth(FlowYieldVaultsClosedBeta.Beta) &FlowYieldVaultsClosedBeta.BetaBadge>(FlowYieldVaultsClosedBeta.UserBetaCapStoragePath)

        let sink = AutoDripConnectors.YieldVaultSink(
            yieldVaultManager: sinkYvManagerCap,
            yieldVaultID: sinkYieldVaultID,
            betaBadge: betaBadgeCap,
            tokenType: Type<@FlowToken.Vault>(),
            uniqueID: nil
        )

        // 3. Calculate and pay fees
        let feePerExecution = 0.001
        let totalFees = UFix64(executions) * feePerExecution

        let feeProvider = signer.storage.borrow<auth(FungibleToken.Withdraw) &{FungibleToken.Provider}>(from: /storage/flowTokenVault)
            ?? panic("Could not borrow FlowToken Vault for fees")
        let feePayment <- feeProvider.withdraw(amount: totalFees)

        // 4. Refund receiver (for cancelled rules)
        let refundReceiver = signer.capabilities.get<&{FungibleToken.Receiver}>(/public/flowTokenReceiver)

        // 5. Create the rule
        self.ruleID = self.manager.createRule(
            source: source,
            sink: sink,
            feePayment: <- feePayment,
            refundReceiver: refundReceiver,
            hooks: [],
            transferAmount: transferAmount,
            interval: interval,
            executions: executions
        )
    }

    post {
        self.manager.getRule(id: self.ruleID) != nil: "Rule was not created"
        self.manager.getRule(id: self.ruleID)!.pendingJobID != nil: "Rule has no pending job scheduled"
    }
}
