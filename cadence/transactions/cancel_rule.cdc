import "AutoDrip"

/// Cancel an active AutoDrip rule
///
/// This will stop future executions and refund any unused pre-paid fees to the rule's refund receiver.
transaction(ruleID: UInt64) {
    prepare(signer: auth(Storage) &Account) {
        let manager = signer.storage.borrow<&AutoDrip.Manager>(from: AutoDrip.ManagerStoragePath)
            ?? panic("Could not borrow AutoDrip Manager")
            
        manager.cancelRule(ruleID: ruleID)
    }
}
