import "FlowTransactionScheduler"
import "FlowTransactionSchedulerUtils"
import "FungibleToken"
import "FlowToken"
import "DeFiActions"
import "AutoDripConnectors"

/// AutoDrip
///
/// Automate recurring portfolio actions (e.g., transfers between Vaults and YieldVaults).
/// Uses FlowTransactionScheduler for non-custodial execution and DeFiActions for modular source/sink logic.
///
/// WORK IN PROGRESS - NOT FOR PRODUCTION USE
access(all) contract AutoDrip {

    /// Storage path for the Manager resource
    access(all) let ManagerStoragePath: StoragePath

    /// Public path for the Manager (querying rules)
    access(all) let ManagerPublicPath: PublicPath

    /// Events
    access(all) event RuleCreated(ruleID: UInt64, owner: Address?, description: String)
    access(all) event RuleCancelled(ruleID: UInt64, owner: Address?, reason: String?)
    access(all) event RuleExecuted(ruleID: UInt64, owner: Address?, description: String)
    access(all) event RuleSkipped(ruleID: UInt64, owner: Address?, reason: String)
    access(all) event RuleExecutionFailed(ruleID: UInt64, owner: Address?, reason: String)
    access(all) event RuleCompleted(ruleID: UInt64, owner: Address?, executionsCompleted: UInt64)
    access(all) event FeesRefunded(ruleID: UInt64, amount: UFix64, receiver: Address?)

    /// Contract-level extensions
    access(self) var extensions: {String: {String: AnyStruct}}

    /// -----------------------------------------------------------------------
    /// Interfaces
    /// -----------------------------------------------------------------------

    /// Hook for custom logic before/after rule execution.
    access(all) struct interface ExecutionHook {
        access(all) fun name(): String
        access(all) fun description(): String
        /// Pre-execution check. Return false to skip execution.
        access(all) fun before(ruleID: UInt64, source: {DeFiActions.Source}, sink: {DeFiActions.Sink}): Bool { return true }
        /// Post-execution callback.
        access(all) fun after(ruleID: UInt64, amountTransferred: UFix64)
    }

    /// -----------------------------------------------------------------------
    /// Rule Logic
    /// -----------------------------------------------------------------------

    /// Record of a single rule execution
    access(all) struct ExecutionRecord {
        /// Scheduler job ID
        access(all) let jobID: UInt64
        /// Execution timestamp
        access(all) let timestamp: UFix64
        /// Amount transferred (0.0 if skipped)
        access(all) let transferAmount: UFix64
        /// Extensible metadata (nested structure)
        access(self) let metadata: {String: {String: AnyStruct}}

        init(jobID: UInt64, timestamp: UFix64, transferAmount: UFix64) {
            self.jobID = jobID
            self.timestamp = timestamp
            self.transferAmount = transferAmount
            self.metadata = {}
        }
    }

    /// A recurring transfer (Source -> Sink) with dedicated prepaid fees.
    access(all) struct Rule {
        /// Permanent rule ID
        access(all) let id: UInt64
        /// Source to withdraw funds from
        access(all) let source: {DeFiActions.Source}
        /// Target to deposit funds to
        access(all) let sink: {DeFiActions.Sink}
        /// Token type being transferred
        access(all) let tokenType: Type
        /// Amount to transfer per execution.
        /// - Fixed amount: transfers up to this amount (limited by source's available balance)
        /// - UFix64.max (sweep): transfers all available (e.g., yield harvesting, rebalancing)
        /// Note: "available" is determined by the source and may exclude reserved minimums.
        access(all) let transferAmount: UFix64
        /// Time interval between transfers (seconds)
        access(all) let interval: UFix64
        /// Fee amount per execution
        access(all) let feePerExecution: UFix64
        /// Next scheduled job ID (always set on creation, nil only after final execution completes)
        access(all) var pendingJobID: UInt64?
        /// Creation timestamp
        access(all) let createdAt: UFix64
        /// Total executions requested
        access(all) let executionsRequested: UInt64
        /// Receiver for any unused fees upon cancellation/completion
        access(all) let refundReceiver: Capability<&{FungibleToken.Receiver}>
        /// Optional list of hooks
        access(all) let hooks: [{ExecutionHook}]
        /// Completed executions (ordered)
        access(all) var executions: [ExecutionRecord]
        /// Extensible metadata (nested structure)
        access(self) var metadata: {String: {String: AnyStruct}}

        init(
            id: UInt64,
            source: {DeFiActions.Source},
            sink: {DeFiActions.Sink},
            tokenType: Type,
            transferAmount: UFix64?,
            interval: UFix64,
            feePerExecution: UFix64,
            pendingJobID: UInt64?,
            executionsRequested: UInt64,
            refundReceiver: Capability<&{FungibleToken.Receiver}>,
            hooks: [{ExecutionHook}]
        ) {
            self.id = id
            self.source = source
            self.sink = sink
            self.tokenType = tokenType
            self.transferAmount = transferAmount ?? UFix64.max
            self.interval = interval
            self.feePerExecution = feePerExecution
            self.pendingJobID = pendingJobID
            self.createdAt = getCurrentBlock().timestamp
            self.executionsRequested = executionsRequested
            self.refundReceiver = refundReceiver
            self.hooks = hooks
            self.executions = []
            self.metadata = {}
        }

        /// Get last execution timestamp (0.0 if never executed)
        access(all) view fun getLastExecutionTimestamp(): UFix64 {
            if self.executions.length == 0 { return 0.0 }
            return self.executions[self.executions.length - 1].timestamp
        }

        /// Get last execution record
        access(all) view fun getLastExecution(): ExecutionRecord? {
            if self.executions.length == 0 { return nil }
            return self.executions[self.executions.length - 1]
        }

        /// Record execution
        access(contract) fun _recordExecution(jobID: UInt64, timestamp: UFix64, transferAmount: UFix64) {
            self.executions.append(ExecutionRecord(
                jobID: jobID,
                timestamp: timestamp,
                transferAmount: transferAmount
            ))
        }

        access(contract) fun _setPendingJobID(_ id: UInt64?) { self.pendingJobID = id }

        /// Check if rule should reschedule
        access(contract) view fun _shouldReschedule(): Bool {
            return UInt64(self.executions.length) < self.executionsRequested
        }

        /// Validate compatibility
        access(contract) fun _validate(): String? {
            if self.source.getSourceType() != self.sink.getSinkType() { return "Type mismatch" }
            return nil
        }

        /// Execute rule with hooks. Returns transfer amount (0.0 if skipped/failed).
        access(contract) fun _execute(): UFix64 {
            // 1. Pre-flight hooks
            for hook in self.hooks {
                if !hook.before(ruleID: self.id, source: self.source, sink: self.sink) { return 0.0 }
            }
            // 2. Transfer
            let vault <- self.source.withdrawAvailable(maxAmount: self.transferAmount)
            let amountTransferred = vault.balance
            if amountTransferred > 0.0 {
                self.sink.depositCapacity(from: &vault as auth(FungibleToken.Withdraw) &{FungibleToken.Vault})
                // 3. Post-flight hooks
                for hook in self.hooks {
                    hook.after(ruleID: self.id, amountTransferred: amountTransferred)
                }
                destroy vault
                return amountTransferred
            } else {
                destroy vault
                return 0.0
            }
        }
    }

    /// -----------------------------------------------------------------------
    /// Manager Resource
    /// -----------------------------------------------------------------------

    access(all) resource interface ManagerPublic {
        access(all) view fun getActiveRules(): [Rule]
        access(all) view fun getRule(id: UInt64): Rule?
        access(all) fun getActiveRulesForSource(_ sourceID: String): [Rule]
        access(all) view fun getRecentCompletedRulesForSource(_ sourceID: String): [Rule]
    }

    /// Minimal execution context passed to the scheduler.
    /// Security: Only contains ruleID; rule data is stored securely in Manager to prevent tampering.
    access(all) struct ExecutionContext {
        access(all) let ruleID: UInt64
        access(contract) init(_ ruleID: UInt64) { self.ruleID = ruleID }
    }

    /// Main resource for managing rules
    access(all) resource Manager: FlowTransactionScheduler.TransactionHandler, ManagerPublic {
        /// Active rules by ID
        access(self) var activeRules: {UInt64: Rule}
        /// Next rule ID counter
        access(self) var nextRuleID: UInt64
        /// Active rules grouped by source (key: "YieldVault:123" or "Vault:A.xxx.FlowToken.Vault")
        access(self) var rulesBySource: {String: [UInt64]}
        /// Completed rules history per source (FIFO, newest last)
        access(self) var completedRulesBySource: {String: [Rule]}
        /// Authorized capability for wrapped scheduler manager
        access(self) var schedulerManagerCap: Capability<auth(FlowTransactionSchedulerUtils.Owner) &{FlowTransactionSchedulerUtils.Manager}>
        /// Self authorized capability for scheduler callbacks
        access(self) var selfCap: Capability<auth(FlowTransactionScheduler.Execute) &Manager>
        /// Per-Rule fee pre-payment vaults (key: ruleID, stores fees for remaining executions)
        access(self) var ruleVaults: @{UInt64: {FungibleToken.Vault}}
        /// Extensible metadata (nested structure)
        access(self) var metadata: {String: {String: AnyStruct}}

        init(
            schedulerManagerCap: Capability<auth(FlowTransactionSchedulerUtils.Owner) &{FlowTransactionSchedulerUtils.Manager}>,
            selfCap: Capability<auth(FlowTransactionScheduler.Execute) &Manager>
        ) {
            self.activeRules = {}
            self.nextRuleID = 0
            self.rulesBySource = {}
            self.completedRulesBySource = {}
            self.schedulerManagerCap = schedulerManagerCap
            self.selfCap = selfCap
            self.ruleVaults <- {}
            self.metadata = {}
        }

        /// -- Views --
        access(all) view fun getActiveRules(): [Rule] { return self.activeRules.values }
        access(all) view fun getRule(id: UInt64): Rule? { return self.activeRules[id] }

        /// Generate consistent Source Key for grouping
        access(self) fun _getSourceKey(_ source: {DeFiActions.Source}): String {
            let info = source.getComponentInfo()
            if let id = info.id {
                return info.type.identifier.concat(":").concat(id.toString())
            }
            return info.type.identifier
        }

        access(all) fun getActiveRulesForSource(_ sourceID: String): [Rule] {
            let rules: [Rule] = []
            for id in self.rulesBySource[sourceID] ?? [] {
                if let rule = self.activeRules[id] { rules.append(rule) }
            }
            return rules
        }

        access(all) view fun getRecentCompletedRulesForSource(_ sourceID: String): [Rule] {
            return self.completedRulesBySource[sourceID] ?? []
        }

        /// -- Rule Lifecycle --

        /// Create a recurring transfer rule.
        /// @param transferAmount: Fixed amount per execution, or nil for sweep (transfer all available).
        ///        "Available" is determined by source (may exclude reserved minimums).
        access(all) fun createRule(
            source: {DeFiActions.Source},
            sink: {DeFiActions.Sink},
            feePayment: @{FungibleToken.Vault},
            refundReceiver: Capability<&{FungibleToken.Receiver}>,
            hooks: [{ExecutionHook}],
            transferAmount: UFix64?,
            interval: UFix64,
            executions: UInt64
        ): UInt64 {
            pre {
                executions > 0: "Executions must be > 0"
                interval >= 60.0: "Interval >= 60s"
                transferAmount == nil || transferAmount! > 0.0: "Transfer amount must be > 0"
                feePayment.getType() == Type<@FlowToken.Vault>(): "Fee payment must be FlowToken"
                refundReceiver.check(): "Invalid refundReceiver capability"
            }

            // Check Fee Sufficiency
            let feePerExecution = 0.001 // TODO: Integrate FlowTransactionScheduler.estimate() for dynamic fees
            let requiredFees = UFix64(executions) * feePerExecution
            if feePayment.balance < requiredFees {
                panic("Insufficient fees provided. Required: ".concat(requiredFees.toString()))
            }

            let ruleID = self.nextRuleID
            self.nextRuleID = self.nextRuleID + 1

            let manager = self.schedulerManagerCap.borrow() ?? panic("Missing scheduler")

            // Fee strategy: consume 1st execution fee now, store rest for future executions
            let paymentVault <- feePayment.withdraw(amount: feePerExecution)

            // Store remaining fees in per-rule vault
            self.ruleVaults[ruleID] <-! feePayment

            // Schedule job
            let jobID = manager.schedule(
                handlerCap: self.selfCap,
                data: ExecutionContext(ruleID),
                timestamp: getCurrentBlock().timestamp + interval,
                priority: FlowTransactionScheduler.Priority.Medium,
                executionEffort: 1000,
                fees: <- (paymentVault as! @FlowToken.Vault)
            )

            // Store rule
            self.activeRules[ruleID] = Rule(
                id: ruleID,
                source: source,
                sink: sink,
                tokenType: source.getSourceType(),
                transferAmount: transferAmount,
                interval: interval,
                feePerExecution: feePerExecution,
                pendingJobID: jobID,
                executionsRequested: executions,
                refundReceiver: refundReceiver,
                hooks: hooks
            )

            // Update map for lookup by source
            let sourceKey = self._getSourceKey(source)
            if self.rulesBySource[sourceKey] == nil { self.rulesBySource[sourceKey] = [] }
            self.rulesBySource[sourceKey]!.append(ruleID)

            emit RuleCreated(
                ruleID: ruleID,
                owner: self.owner?.address,
                description: "Drip from ".concat(sourceKey).concat(" to ").concat(sink.getType().identifier)
            )

            return ruleID
        }

        // Cancel rule and associated scheduled job
        access(all) fun cancelRule(ruleID: UInt64) {
            self._internalCancelRule(ruleID: ruleID, reason: "Manual Cancellation")
        }

        /// Internal cancellation
        access(self) fun _internalCancelRule(ruleID: UInt64, reason: String) {
            if let rule = self.activeRules.remove(key: ruleID) {
                if let jobID = rule.pendingJobID {
                    if let manager = self.schedulerManagerCap.borrow() {
                        let refund <- manager.cancel(id: jobID)
                        // Return refunded fees to the rule's refund receiver if valid, otherwise deposit to contract vault
                        if refund.balance > 0.0 {
                            if rule.refundReceiver.check() {
                                rule.refundReceiver.borrow()!.deposit(from: <- refund)
                            } else {
                                let contractVault = AutoDrip.account.storage.borrow<auth(FungibleToken.Withdraw) &FlowToken.Vault>(from: /storage/flowTokenVault)
                                    ?? panic("Could not borrow contract FlowToken vault")
                                contractVault.deposit(from: <- refund)
                            }
                        } else {
                            destroy refund
                        }
                    }
                }

                // Refund Remaining Fees
                if let vault <- self.ruleVaults.remove(key: ruleID) {
                    let amount = vault.balance
                    if amount > 0.0 {
                        if rule.refundReceiver.check() {
                            rule.refundReceiver.borrow()!.deposit(from: <- vault)
                            emit FeesRefunded(ruleID: ruleID, amount: amount, receiver: rule.refundReceiver.address)
                        } else {
                            // Invalid receiver - deposit to contract vault
                            let contractVault = AutoDrip.account.storage.borrow<auth(FungibleToken.Withdraw) &FlowToken.Vault>(from: /storage/flowTokenVault)
                                ?? panic("Could not borrow contract FlowToken vault")
                            contractVault.deposit(from: <- vault)
                        }
                    } else {
                        destroy vault
                    }
                }

                let sourceKey = self._getSourceKey(rule.source)
                if let ids = self.rulesBySource[sourceKey] {
                    if let index = ids.firstIndex(of: ruleID) {
                        ids.remove(at: index)
                        if ids.length == 0 {
                            self.rulesBySource.remove(key: sourceKey)
                        } else {
                            self.rulesBySource[sourceKey] = ids
                        }
                    }
                }
                emit RuleCancelled(ruleID: ruleID, owner: self.owner?.address, reason: reason)
            }
        }

        access(FlowTransactionScheduler.Execute) fun executeTransaction(id: UInt64, data: AnyStruct?) {
            let context = data as! ExecutionContext? ?? panic("Invalid execution context")
            let rule = &self.activeRules[context.ruleID] as &Rule?
                ?? panic("Rule not found for ID: ".concat(context.ruleID.toString()))

            // Verify job ID matches to prevent stale/duplicate execution
            assert(rule.pendingJobID != nil, message: "No active job ID")

            // Prevent manual scheduling bypass - verify job ID matches
            assert(rule.pendingJobID == id, message: "Job ID mismatch: expected ".concat(rule.pendingJobID!.toString()).concat(", got ").concat(id.toString()))

            // Validate rule and capabilities
            if let error = rule._validate() {
                self._internalCancelRule(ruleID: rule.id, reason: error)
                emit RuleExecutionFailed(ruleID: rule.id, owner: self.owner?.address, reason: error)
                return
            }

            // Execute
            let transferAmount = rule._execute()
            if transferAmount > 0.0 {
                emit RuleExecuted(ruleID: rule.id, owner: self.owner?.address, description: "Success")
                }
            else {
                emit RuleSkipped(ruleID: rule.id, owner: self.owner?.address, reason: "Skipped")
            }
            rule._recordExecution(jobID: id, timestamp: getCurrentBlock().timestamp, transferAmount: transferAmount)

            // Schedule next execution or archive
            if rule._shouldReschedule() {
                self._scheduleNextExecution(rule: rule, context: context)
            } else {
                self._archiveCompletedRule(ruleID: rule.id)
            }
        }

        /// Schedule the next execution for a rule
        access(self) fun _scheduleNextExecution(rule: &Rule, context: ExecutionContext) {
            let manager = self.schedulerManagerCap.borrow() ?? panic("Missing scheduler")

            // Fetch next fee from rule's prepaid vault
            if let vault = &self.ruleVaults[rule.id] as auth(FungibleToken.Withdraw) &{FungibleToken.Vault}? {
                if vault.balance >= rule.feePerExecution {
                    let paymentVault <- vault.withdraw(amount: rule.feePerExecution)
                    let newJobID = manager.schedule(
                        handlerCap: self.selfCap,
                        data: context,
                        timestamp: getCurrentBlock().timestamp + rule.interval,
                        priority: FlowTransactionScheduler.Priority.Medium,
                        executionEffort: 1000,
                        fees: <- (paymentVault as! @FlowToken.Vault)
                    )
                    rule._setPendingJobID(newJobID)
                    return
                }
            }

            // Fee check failed - refund remaining fees if possible, otherwise deposit to contract vault
            if let rule = self.activeRules.remove(key: rule.id) {
                if let vault <- self.ruleVaults.remove(key: rule.id) {
                    let amount = vault.balance
                    if amount > 0.0 {
                        if rule.refundReceiver.check() {
                            rule.refundReceiver.borrow()!.deposit(from: <- vault)
                            emit FeesRefunded(ruleID: rule.id, amount: amount, receiver: rule.refundReceiver.address)
                        } else {
                            let contractVault = AutoDrip.account.storage.borrow<auth(FungibleToken.Withdraw) &FlowToken.Vault>(from: /storage/flowTokenVault)
                                ?? panic("Could not borrow contract FlowToken vault")
                            contractVault.deposit(from: <- vault)
                        }
                    } else {
                        destroy vault
                    }
                }
            }
            emit RuleExecutionFailed(ruleID: rule.id, owner: self.owner?.address, reason: "Fee check failed")
        }
        
        access(self) fun _archiveCompletedRule(ruleID: UInt64) {
            if let rule = self.activeRules.remove(key: ruleID) {
                // Cleanup vault (should be empty, but just in case refund any remainder)
                if let vault <- self.ruleVaults.remove(key: ruleID) {
                    let amount = vault.balance
                    if amount > 0.0 {
                        if rule.refundReceiver.check() {
                            rule.refundReceiver.borrow()!.deposit(from: <- vault)
                            emit FeesRefunded(ruleID: ruleID, amount: amount, receiver: rule.refundReceiver.address)
                        } else {
                            // Invalid receiver - deposit to contract vault
                            let contractVault = AutoDrip.account.storage.borrow<auth(FungibleToken.Withdraw) &FlowToken.Vault>(from: /storage/flowTokenVault)
                                ?? panic("Could not borrow contract FlowToken vault")
                            contractVault.deposit(from: <- vault)
                        }
                    } else {
                        destroy vault
                    }
                }

                let sourceKey = self._getSourceKey(rule.source)
                if let ids = self.rulesBySource[sourceKey] {
                    if let index = ids.firstIndex(of: ruleID) {
                        ids.remove(at: index)
                        if ids.length == 0 {
                            self.rulesBySource.remove(key: sourceKey)
                        } else {
                            self.rulesBySource[sourceKey] = ids
                        }
                    }
                }
                if let maxHistory = AutoDrip._getMaxRecentCompletedRulesPerSource() {
                    if self.completedRulesBySource[sourceKey] == nil { self.completedRulesBySource[sourceKey] = [] }
                    self.completedRulesBySource[sourceKey]!.append(rule)
                    let currentLen = self.completedRulesBySource[sourceKey]!.length
                    if currentLen > maxHistory {
                        self.completedRulesBySource[sourceKey] = self.completedRulesBySource[sourceKey]!.slice(from: currentLen - maxHistory, upTo: currentLen)
                    }
                }

                emit RuleCompleted(ruleID: ruleID, owner: self.owner?.address, executionsCompleted: UInt64(rule.executions.length))
            }
        }

        access(all) view fun getViews(): [Type] { return [Type<StoragePath>(), Type<PublicPath>()] }
        access(all) fun resolveView(_ view: Type): AnyStruct? {
            switch view {
            case Type<StoragePath>(): return AutoDrip.ManagerStoragePath
            case Type<PublicPath>(): return AutoDrip.ManagerPublicPath
            default: return nil
            }
        }
    }

    /// Accessors for Config
    access(contract) view fun _getMaxRecentCompletedRulesPerSource(): Int? { return self._validation()["maxRecentCompletedRulesPerSource"] as? Int }

    // Strict validation minimums only, users self-validate or sponsors co-sign
    access(contract) view fun _validation(): {String: AnyStruct} {
        return {"maxRecentCompletedRulesPerSource": 5}
    }

    /// Create manager
    access(all) fun createManager(
        schedulerManagerCap: Capability<auth(FlowTransactionSchedulerUtils.Owner) &{FlowTransactionSchedulerUtils.Manager}>,
        selfCap: Capability<auth(FlowTransactionScheduler.Execute) &Manager>
    ): @Manager {
        return <- create Manager(
            schedulerManagerCap: schedulerManagerCap,
            selfCap: selfCap
        )
    }

    init() {
        self.ManagerStoragePath = /storage/AutoDripManager
        self.ManagerPublicPath = /public/AutoDripManager
        self.extensions = {}
    }
}
