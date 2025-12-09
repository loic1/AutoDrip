# AutoDrip

Non-custodial automation for recurring fund transfers on Flow blockchain using **FlowTransactionScheduler**.

**Status: Work in Progress - Not for Production**

## Use Cases

- **DCA**: Periodically move funds from wallet to YieldVault
- **Yield Reinvesting**: Sweep yield surplus into higher-risk/higher-yield vaults
- **Rebalancing**: Move funds between vaults on a schedule
- **Portfolio Allocation**: Split deposits across multiple targets

## Architecture

- **AutoDrip.cdc**: Core contract with `Rule` (defines automation) and `Manager` (executes rules)
- **AutoDripConnectors.cdc**: Reusable connectors implementing `DeFiActions.Source`/`Sink`:
  - `VaultSource` / `VaultSink`: Standard FungibleToken vaults
  - `YieldVaultSource` / `YieldVaultSink`: FlowYieldVaults integration
  - `SplitSink`: Split deposits across multiple sinks by ratio

## Rule Configuration

| Parameter | Description |
|-----------|-------------|
| `source` | `DeFiActions.Source` - where funds come from |
| `sink` | `DeFiActions.Sink` - where funds go |
| `transferAmount` | Fixed amount per execution, or `nil` for sweep (all available) |
| `interval` | Seconds between transfers (min: 60s) |
| `executions` | Total number of executions |
| `hooks` | Optional `ExecutionHook` callbacks for custom logic |

## Fee Model

- Prepaid for all executions upfront at rule creation
- Unused fees refunded on cancellation/completion
