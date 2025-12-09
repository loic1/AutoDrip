import "AutoDrip"

/// Script to get detailed execution history for a specific rule
///
access(all) fun main(account: Address, ruleID: UInt64): RuleExecutionDetails {
    let managerRef = getAccount(account)
        .capabilities.borrow<&{AutoDrip.ManagerPublic}>(/public/AutoDripManager)
        ?? panic("Could not borrow manager")

    let rule = managerRef.getRule(id: ruleID)
        ?? panic("Rule not found")

    return RuleExecutionDetails(
        ruleID: rule.id,
        executionsRequested: rule.executionsRequested,
        executionsCompleted: UInt64(rule.executions.length),
        pendingJobID: rule.pendingJobID,
        createdAt: rule.createdAt,
        lastExecutionTimestamp: rule.getLastExecutionTimestamp(),
        executions: rule.executions,
        isComplete: UInt64(rule.executions.length) >= rule.executionsRequested
    )
}

access(all) struct RuleExecutionDetails {
    access(all) let ruleID: UInt64
    access(all) let executionsRequested: UInt64
    access(all) let executionsCompleted: UInt64
    access(all) let pendingJobID: UInt64?
    access(all) let createdAt: UFix64
    access(all) let lastExecutionTimestamp: UFix64
    access(all) let executions: [AutoDrip.ExecutionRecord]
    access(all) let isComplete: Bool

    init(
        ruleID: UInt64,
        executionsRequested: UInt64,
        executionsCompleted: UInt64,
        pendingJobID: UInt64?,
        createdAt: UFix64,
        lastExecutionTimestamp: UFix64,
        executions: [AutoDrip.ExecutionRecord],
        isComplete: Bool
    ) {
        self.ruleID = ruleID
        self.executionsRequested = executionsRequested
        self.executionsCompleted = executionsCompleted
        self.pendingJobID = pendingJobID
        self.createdAt = createdAt
        self.lastExecutionTimestamp = lastExecutionTimestamp
        self.executions = executions
        self.isComplete = isComplete
    }
}
