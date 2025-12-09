import "AutoDrip"
import "AutoDripConnectors"
import "FungibleToken"
import "FlowToken"
import "DeFiActions"

/// Create a Vault → Vault recurring transfer rule
///
/// This creates an automated recurring transfer between any two fungible token vaults.
/// Works with any FungibleToken-compliant vault (FLOW, USDC, etc.)
///
/// @param transferAmount - Fixed amount to transfer each execution
/// @param interval - Seconds between executions (e.g., 86400 = daily, 604800 = weekly)
/// @param executions - Number of times to execute
/// @param senderPathIdentifier - Storage path identifier for source vault (e.g., "flowTokenVault")
/// @param receiverPathIdentifier - Public path identifier for receiver (e.g., "flowTokenReceiver")
/// @param vaultTypeIdentifier - Type identifier of the token (e.g., "A.1654653399040a61.FlowToken.Vault")
///
transaction(
    transferAmount: UFix64,
    interval: UFix64,
    executions: UInt64,
    senderPathIdentifier: String,
    receiverPathIdentifier: String,
    vaultTypeIdentifier: String
) {
    let manager: &AutoDrip.Manager
    let ruleID: UInt64

    prepare(signer: auth(Storage, Capabilities) &Account) {
        self.manager = signer.storage.borrow<&AutoDrip.Manager>(from: AutoDrip.ManagerStoragePath)
            ?? panic("Could not borrow AutoDrip Manager. Please run setup_autodrip.cdc first.")

        // Parse paths from identifiers
        let storagePath = StoragePath(identifier: senderPathIdentifier)
            ?? panic("Could not construct storage path from identifier: ".concat(senderPathIdentifier))
        let receiverPath = PublicPath(identifier: receiverPathIdentifier)
            ?? panic("Could not construct public path from identifier: ".concat(receiverPathIdentifier))

        // Parse vault type
        let vaultType = CompositeType(vaultTypeIdentifier)
            ?? panic("Could not construct vault type from identifier: ".concat(vaultTypeIdentifier))

        // 1. Source: Any FungibleToken Vault
        let providerCap = signer.capabilities.storage.issue<auth(FungibleToken.Withdraw) &{FungibleToken.Provider, FungibleToken.Balance}>(storagePath)
        let source = AutoDripConnectors.VaultSource(
            providerCap: providerCap,
            tokenType: vaultType,
            minimumBalance: 0.0, // Vault-to-vault uses exact amounts, no surplus logic
            uniqueID: nil
        )

        // 2. Sink: Any FungibleToken Receiver
        let receiverCap = signer.capabilities.get<&{FungibleToken.Receiver}>(receiverPath)
        let sink = AutoDripConnectors.VaultSink(
            receiverCap: receiverCap,
            tokenType: vaultType,
            uniqueID: nil
        )

        // 3. Calculate and pay fees (always in FLOW)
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