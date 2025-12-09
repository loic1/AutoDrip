import "AutoDrip"

/// Script to query AutoDrip rules for an account
///
access(all) fun main(account: Address): [AutoDrip.Rule] {
    let managerRef = getAccount(account)
        .capabilities.borrow<&{AutoDrip.ManagerPublic}>(/public/AutoDripManager)
        ?? panic("Could not borrow manager")

    return managerRef.getActiveRules()
}
