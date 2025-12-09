import "AutoDrip"
import "AutoDripConnectors"
import "FlowYieldVaults"
import "FlowYieldVaultsClosedBeta"
import "FungibleToken"
import "FlowToken"
import "DeFiActions"

/// Create a Vault → YieldVault deposit rule
///
/// This automatically deposits a fixed amount from your vault into a yield vault on a schedule.
///
/// @param yieldVaultID - ID of the target yield vault
/// @param transferAmount - Fixed amount to deposit per execution
/// @param interval - Seconds between executions (e.g., 86400 = daily, 604800 = weekly)
/// @param executions - Number of times to execute
/// @param sourceVaultPath - Storage path of source vault (default: /storage/flowTokenVault)
///
transaction(
    yieldVaultID: UInt64,
    transferAmount: UFix64,
    interval: UFix64,
    executions: UInt64,
    sourceVaultPath: StoragePath
) {
    let manager: &AutoDrip.Manager
    let ruleID: UInt64

    prepare(signer: auth(Storage, Capabilities) &Account) {
        self.manager = signer.storage.borrow<&AutoDrip.Manager>(from: AutoDrip.ManagerStoragePath)
            ?? panic("Could not borrow AutoDrip Manager. Please run setup_autodrip.cdc first.")

        // 1. Source: FlowToken Vault
        let providerCap = signer.capabilities.storage.issue<auth(FungibleToken.Withdraw) &{FungibleToken.Provider, FungibleToken.Balance}>(sourceVaultPath)
        let source = AutoDripConnectors.VaultSource(
            providerCap: providerCap,
            tokenType: Type<@FlowToken.Vault>(),
            minimumBalance: 0.0, // Fixed amount mode only
            uniqueID: nil
        )

        // 2. Sink: Yield Vault
        let yvManagerCap = signer.capabilities.storage.issue<&FlowYieldVaults.YieldVaultManager>(FlowYieldVaults.YieldVaultManagerStoragePath)
        let betaBadgeCap = signer.capabilities.storage.issue<auth(FlowYieldVaultsClosedBeta.Beta) &FlowYieldVaultsClosedBeta.BetaBadge>(FlowYieldVaultsClosedBeta.UserBetaCapStoragePath)

        let sink = AutoDripConnectors.YieldVaultSink(
            yieldVaultManager: yvManagerCap,
            yieldVaultID: yieldVaultID,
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
