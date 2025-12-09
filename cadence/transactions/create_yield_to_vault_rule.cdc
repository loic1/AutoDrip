import "AutoDrip"
import "AutoDripConnectors"
import "FlowYieldVaults"
import "FungibleToken"
import "FlowToken"
import "DeFiActions"

/// Create a YieldVault → Vault withdrawal rule
///
/// This automatically withdraws a fixed amount from a yield vault to your regular vault on a schedule.
/// Perfect for taking regular distributions from yield-generating positions.
///
/// @param yieldVaultID - ID of the source yield vault
/// @param transferAmount - Fixed amount to withdraw per execution
/// @param interval - Seconds between executions (e.g., 2592000 = monthly)
/// @param executions - Number of times to execute
/// @param receiverPath - Public path of receiver vault (default: /public/flowTokenReceiver)
///
transaction(
    yieldVaultID: UInt64,
    transferAmount: UFix64,
    interval: UFix64,
    executions: UInt64,
    receiverPath: PublicPath
) {
    let manager: &AutoDrip.Manager
    let ruleID: UInt64

    prepare(signer: auth(Storage, Capabilities) &Account) {
        self.manager = signer.storage.borrow<&AutoDrip.Manager>(from: AutoDrip.ManagerStoragePath)
            ?? panic("Could not borrow AutoDrip Manager. Please run setup_autodrip.cdc first.")

        // 1. Source: Yield Vault
        let yvManagerCap = signer.capabilities.storage.issue<auth(FungibleToken.Withdraw) &FlowYieldVaults.YieldVaultManager>(FlowYieldVaults.YieldVaultManagerStoragePath)
        let source = AutoDripConnectors.YieldVaultSource(
            yieldVaultManager: yvManagerCap,
            yieldVaultID: yieldVaultID,
            minimumBalance: 0.0, // Fixed amount mode only
            tokenType: Type<@FlowToken.Vault>(),
            uniqueID: nil
        )

        // 2. Sink: FlowToken Receiver
        let receiverCap = signer.capabilities.get<&{FungibleToken.Receiver}>(receiverPath)
        let sink = AutoDripConnectors.VaultSink(
            receiverCap: receiverCap,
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
