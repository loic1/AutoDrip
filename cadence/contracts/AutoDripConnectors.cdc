import "FungibleToken"
import "FlowYieldVaults"
import "FlowYieldVaultsClosedBeta"
import "DeFiActions"
import "DeFiActionsUtils"

/// AutoDripConnectors
///
/// Collection of reusable connector structs for the AutoDrip engine.
/// These implement the generic `DeFiActions.Source` and `DeFiActions.Sink` interfaces.
///
/// Connectors:
/// - VaultSink: Encapsulates depositing into a standard FungibleToken.Vault
/// - VaultSource: Encapsulates withdrawing from a FungibleToken.Provider (with Surplus logic)
/// - YieldVaultSink: Encapsulates depositing into FlowYieldVaults
/// - YieldVaultSource: Encapsulates withdrawing from FlowYieldVaults
/// - SplitSink: Splits a deposit across multiple downstream Sinks (Portfolio Allocation)
///
/// WORK IN PROGRESS - NOT FOR PRODUCTION USE
access(all) contract AutoDripConnectors {

    /// VaultSink
    /// A generic sink for FungibleToken Vaults
    access(all) struct VaultSink : DeFiActions.Sink {
        access(self) let receiverCap: Capability<&{FungibleToken.Receiver}>
        access(self) let tokenType: Type
        access(contract) var uniqueID: DeFiActions.UniqueIdentifier?

        init(
            receiverCap: Capability<&{FungibleToken.Receiver}>,
            tokenType: Type,
            uniqueID: DeFiActions.UniqueIdentifier?
        ) {
            self.receiverCap = receiverCap
            self.tokenType = tokenType
            self.uniqueID = uniqueID
        }

        access(all) view fun getSinkType(): Type {
            return self.tokenType
        }
        
        access(all) fun minimumCapacity(): UFix64 {
            return UFix64.max
        }
        
        access(all) fun depositCapacity(from: auth(FungibleToken.Withdraw) &{FungibleToken.Vault}) {
            if !self.receiverCap.check() {
                // If receiver is broken, we panic to revert transaction, preserving funds
                panic("Invalid Receiver Capability")
            }
            if from.balance == 0.0 { return }
            let vault <- from.withdraw(amount: from.balance)
            self.receiverCap.borrow()!.deposit(from: <- vault)
        }

        access(all) fun getComponentInfo(): DeFiActions.ComponentInfo {
            return DeFiActions.ComponentInfo(
                type: self.getType(),
                id: self.id(),
                innerComponents: [] as [DeFiActions.ComponentInfo]
            )
        }
        
        access(contract) view fun copyID(): DeFiActions.UniqueIdentifier? {
            return self.uniqueID
        }
        
        access(contract) fun setID(_ id: DeFiActions.UniqueIdentifier?) {
            self.uniqueID = id
        }
    }

    /// VaultSource
    /// A generic source for FungibleToken Vaults with built-in Surplus logic
    access(all) struct VaultSource : DeFiActions.Source {
        access(self) let providerCap: Capability<auth(FungibleToken.Withdraw) &{FungibleToken.Provider, FungibleToken.Balance}>
        access(self) let tokenType: Type
        access(contract) var uniqueID: DeFiActions.UniqueIdentifier?
        
        /// Minimum balance to keep in the vault. 
        /// Used for "Surplus" transfers: available = balance - minimumBalance
        access(all) let minimumBalance: UFix64

        init(
            providerCap: Capability<auth(FungibleToken.Withdraw) &{FungibleToken.Provider, FungibleToken.Balance}>,
            tokenType: Type,
            minimumBalance: UFix64, // Set to 0.0 for "Total Balance" or "Fixed Amount" mode
            uniqueID: DeFiActions.UniqueIdentifier?
        ) {
            self.providerCap = providerCap
            self.tokenType = tokenType
            self.minimumBalance = minimumBalance
            self.uniqueID = uniqueID
        }

        access(all) view fun getSourceType(): Type {
            return self.tokenType
        }

        access(all) fun minimumAvailable(): UFix64 {
            if let vault = self.providerCap.borrow() {
                if vault.balance > self.minimumBalance {
                    return vault.balance - self.minimumBalance
                }
            }
            return 0.0
        }

        access(FungibleToken.Withdraw) fun withdrawAvailable(maxAmount: UFix64): @{FungibleToken.Vault} {
            pre {
                self.providerCap.check(): "Invalid Provider Capability"
            }
            let available = self.minimumAvailable()
            if available == 0.0 || maxAmount == 0.0 {
                return <- DeFiActionsUtils.getEmptyVault(self.tokenType)
            }
            // If requested amount is greater than what's available (Surplus), take available.
            // If requested amount is less (Fixed), take requested.
            let withdrawAmount = available < maxAmount ? available : maxAmount

            return <- self.providerCap.borrow()!.withdraw(amount: withdrawAmount)
        }

        access(all) fun getComponentInfo(): DeFiActions.ComponentInfo {
            return DeFiActions.ComponentInfo(
                type: self.getType(),
                id: self.id(),
                innerComponents: [] as [DeFiActions.ComponentInfo]
            )
        }
        
        access(contract) view fun copyID(): DeFiActions.UniqueIdentifier? { return self.uniqueID }
        access(contract) fun setID(_ id: DeFiActions.UniqueIdentifier?) {
            self.uniqueID = id
        }
    }

    /// YieldVaultSink
    /// Wraps FlowYieldVaults manager to deposit funds
    access(all) struct YieldVaultSink: DeFiActions.Sink {
        access(self) let yieldVaultManager: Capability<&FlowYieldVaults.YieldVaultManager>
        access(self) let yieldVaultID: UInt64
        access(self) let betaBadge: Capability<auth(FlowYieldVaultsClosedBeta.Beta) &FlowYieldVaultsClosedBeta.BetaBadge>
        access(contract) var uniqueID: DeFiActions.UniqueIdentifier?
        access(self) let tokenType: Type

        init(
            yieldVaultManager: Capability<&FlowYieldVaults.YieldVaultManager>,
            yieldVaultID: UInt64,
            betaBadge: Capability<auth(FlowYieldVaultsClosedBeta.Beta) &FlowYieldVaultsClosedBeta.BetaBadge>,
            tokenType: Type,
            uniqueID: DeFiActions.UniqueIdentifier?
        ) {
            self.yieldVaultManager = yieldVaultManager
            self.yieldVaultID = yieldVaultID
            self.betaBadge = betaBadge
            self.tokenType = tokenType
            self.uniqueID = uniqueID
        }

        access(all) view fun getYieldVaultID(): UInt64 {
            return self.yieldVaultID
        }

        access(all) view fun getSinkType(): Type {
            return self.tokenType
        }
        
        access(all) fun minimumCapacity(): UFix64 {
            return UFix64.max
        }

        access(all) fun depositCapacity(from: auth(FungibleToken.Withdraw) &{FungibleToken.Vault}) {
            pre {
                self.yieldVaultManager.check(): "Invalid YieldVaultManager Capability"
                self.betaBadge.check(): "Invalid BetaBadge Capability"
            }
            if from.balance == 0.0 { return }
            let vault <- from.withdraw(amount: from.balance)
            self.yieldVaultManager.borrow()!.depositToYieldVault(
                betaRef: self.betaBadge.borrow()!,
                self.yieldVaultID,
                from: <- vault
            )
        }

        access(all) fun getComponentInfo(): DeFiActions.ComponentInfo {
            return DeFiActions.ComponentInfo(type: self.getType(), id: self.id(), innerComponents: [] as [DeFiActions.ComponentInfo])
        }
        
        access(contract) view fun copyID(): DeFiActions.UniqueIdentifier? { return self.uniqueID }
        access(contract) fun setID(_ id: DeFiActions.UniqueIdentifier?) {
            self.uniqueID = id
        }
    }

    /// YieldVaultSource
    /// Wraps FlowYieldVaults manager to withdraw funds
    access(all) struct YieldVaultSource: DeFiActions.Source {
        access(self) let yieldVaultManager: Capability<auth(FungibleToken.Withdraw) &FlowYieldVaults.YieldVaultManager>
        access(self) let yieldVaultID: UInt64
        access(self) let minimumBalance: UFix64
        access(self) let tokenType: Type
        access(contract) var uniqueID: DeFiActions.UniqueIdentifier?

        init(
            yieldVaultManager: Capability<auth(FungibleToken.Withdraw) &FlowYieldVaults.YieldVaultManager>,
            yieldVaultID: UInt64,
            minimumBalance: UFix64,
            tokenType: Type,
            uniqueID: DeFiActions.UniqueIdentifier?
        ) {
            self.yieldVaultManager = yieldVaultManager
            self.yieldVaultID = yieldVaultID
            self.minimumBalance = minimumBalance
            self.tokenType = tokenType
            self.uniqueID = uniqueID
        }

        access(all) view fun getYieldVaultID(): UInt64 {
            return self.yieldVaultID
        }

        access(all) view fun getSourceType(): Type {
            return self.tokenType
        }

        access(all) fun minimumAvailable(): UFix64 {
            if let manager = self.yieldVaultManager.borrow() {
                if let vault = manager.borrowYieldVault(id: self.yieldVaultID) {
                    let balance = vault.getYieldVaultBalance()
                    if balance > self.minimumBalance {
                        return balance - self.minimumBalance
                    }
                }
            }
            return 0.0
        }

        access(FungibleToken.Withdraw) fun withdrawAvailable(maxAmount: UFix64): @{FungibleToken.Vault} {
            pre {
                self.yieldVaultManager.check(): "Invalid YieldVaultManager Capability"
            }
            let available = self.minimumAvailable()
            if available == 0.0 {
                return <- DeFiActionsUtils.getEmptyVault(self.tokenType)
            }
            let withdrawAmount = available < maxAmount ? available : maxAmount
            return <- self.yieldVaultManager.borrow()!.withdrawFromYieldVault(self.yieldVaultID, amount: withdrawAmount)
        }

        access(all) fun getComponentInfo(): DeFiActions.ComponentInfo {
            return DeFiActions.ComponentInfo(type: self.getType(), id: self.id(), innerComponents: [] as [DeFiActions.ComponentInfo])
        }
        access(contract) view fun copyID(): DeFiActions.UniqueIdentifier? { return self.uniqueID }
        access(contract) fun setID(_ id: DeFiActions.UniqueIdentifier?) {
            self.uniqueID = id
        }
    }

    /// SplitSink
    /// A generic sink that splits deposits between multiple target sinks based on defined ratios.
    access(all) struct SplitSink : DeFiActions.Sink {
        access(all) let sinks: [{DeFiActions.Sink}]
        access(all) let ratios: [UFix64] // Must sum to 1.0 (or close to it)
        access(all) let tokenType: Type
        access(contract) var uniqueID: DeFiActions.UniqueIdentifier?

        init(
            sinks: [{DeFiActions.Sink}],
            ratios: [UFix64],
            tokenType: Type,
            uniqueID: DeFiActions.UniqueIdentifier?
        ) {
            pre {
                sinks.length == ratios.length : "Sinks and Ratios length mismatch"
                sinks.length > 0 : "Must provide at least one sink"
            }

            // Validate ratios sum to exactly 1.0
            var ratioSum: UFix64 = 0.0
            for ratio in ratios {
                ratioSum = ratioSum + ratio
            }
            assert(ratioSum == 1.0, message: "Ratios must sum to 1.0 (got ".concat(ratioSum.toString()).concat(")"))

            // Check type consistency
            for sink in sinks {
                assert(sink.getSinkType() == tokenType, message: "Sink token type mismatch")
            }

            self.sinks = sinks
            self.ratios = ratios
            self.tokenType = tokenType
            self.uniqueID = uniqueID
        }

        access(all) view fun getSinkType(): Type {
            return self.tokenType
        }
        
        access(all) fun minimumCapacity(): UFix64 {
             // In complex scenarios, we might check min capacity of all subsinks.
            return UFix64.max
        }

        access(all) fun depositCapacity(from: auth(FungibleToken.Withdraw) &{FungibleToken.Vault}) {
            let totalAmount = from.balance
            if totalAmount == 0.0 {
                return // Nothing to do
            }

            // Iterate all but the last sink
            var i = 0
            while i < self.sinks.length - 1 {
                let ratio = self.ratios[i]
                let amountToDeposit = totalAmount * ratio

                if amountToDeposit > 0.0 {
                    let partVault <- from.withdraw(amount: amountToDeposit)
                    self.sinks[i].depositCapacity(from: &partVault as auth(FungibleToken.Withdraw) &{FungibleToken.Vault})
                    // Return any rejected funds back to source vault
                    if partVault.balance > 0.0 {
                        from.deposit(from: <- partVault)
                    } else {
                        destroy partVault
                    }
                }
                i = i + 1
            }

            // Send the REMAINDER to the last sink to avoid dust/rounding errors
            if from.balance > 0.0 {
                self.sinks[self.sinks.length - 1].depositCapacity(from: from)
            }
        }

        access(all) fun getComponentInfo(): DeFiActions.ComponentInfo {
            let innerInfos: [DeFiActions.ComponentInfo] = []
            for s in self.sinks {
                innerInfos.append(s.getComponentInfo())
            }

            return DeFiActions.ComponentInfo(
                type: self.getType(),
                id: self.id(),
                innerComponents: innerInfos
            )
        }
        
        access(contract) view fun copyID(): DeFiActions.UniqueIdentifier? { return self.uniqueID }
        access(contract) fun setID(_ id: DeFiActions.UniqueIdentifier?) {
            self.uniqueID = id
        }
    }
}
