import "AutoDrip"
import "FlowTransactionScheduler"
import "FlowTransactionSchedulerUtils"

/// Setup AutoDrip Manager
///
transaction {
    prepare(signer: auth(Storage, Capabilities) &Account) {
        
        // Setup Scheduler Manager if missing
        if signer.storage.borrow<&AnyStruct>(from: FlowTransactionSchedulerUtils.managerStoragePath) == nil {
            signer.storage.save(
                <- FlowTransactionSchedulerUtils.createManager(),
                to: FlowTransactionSchedulerUtils.managerStoragePath
            )
        }
        
        // Setup AutoDrip Manager if missing
        if signer.storage.borrow<&AutoDrip.Manager>(from: AutoDrip.ManagerStoragePath) == nil {
            
            // Create Scheduler Manager capability
            let schedulerCap = signer.capabilities.storage.issue<auth(FlowTransactionSchedulerUtils.Owner) &{FlowTransactionSchedulerUtils.Manager}>(FlowTransactionSchedulerUtils.managerStoragePath)
        
            // Create self capability
            let selfCap = signer.capabilities.storage.issue<auth(FlowTransactionScheduler.Execute) &AutoDrip.Manager>(AutoDrip.ManagerStoragePath)
            
            // Create and save AutoDrip Manager
            signer.storage.save(
                <- AutoDrip.createManager(schedulerManagerCap: schedulerCap, selfCap: selfCap),
                to: AutoDrip.ManagerStoragePath
            )
            
            // Create and publish public capability for AutoDrip Manager
            let publicCap = signer.capabilities.storage.issue<&{AutoDrip.ManagerPublic}>(AutoDrip.ManagerStoragePath)
            signer.capabilities.publish(publicCap, at: AutoDrip.ManagerPublicPath)
        }
    }
}
