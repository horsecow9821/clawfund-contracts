# Mythril Security Scan Report

**Date**: 2026-04-05
**Tool**: Mythril v0.24.8
**Scope**: 11 M1+M2 core contracts
**Configuration**: `--solc-json mythril-config.json --execution-timeout 120 --max-depth 12` (Governance.sol used `--execution-timeout 300`)

## Summary

| # | Contract | Findings | Severity | Status |
|---|----------|----------|----------|--------|
| 1 | OPCToken.sol | 0 issues | - | Clean |
| 2 | BurnManager.sol | 0 issues | - | Clean |
| 3 | FundIsolation.sol | 0 issues | - | Clean |
| 4 | Treasury.sol | 1 issue | Low | SWC-116 (block.timestamp) |
| 5 | AirdropVesting.sol | 0 issues | - | Clean |
| 6 | FounderVesting.sol | 1 issue | Low | SWC-116 (block.timestamp) |
| 7 | LiquidityVesting.sol | 1 issue | Low | SWC-116 (block.timestamp) |
| 8 | FounderFee.sol | 0 issues | - | Clean |
| 9 | ManualPriceOracle.sol | 1 issue | Low | SWC-116 (block.timestamp) |
| 10 | Governance.sol | 0 issues | - | Clean |
| 11 | IdentityGateway.sol | 1 issue | Low | SWC-107 (external call) |

**Total**: 5 findings across 5 contracts, all Low severity. 6 contracts fully clean.

## Detailed Findings

### 1. OPCToken.sol

```
The analysis was completed successfully. No issues were detected.
```

### 2. BurnManager.sol

```
The analysis was completed successfully. No issues were detected.
```

### 3. FundIsolation.sol

```
The analysis was completed successfully. No issues were detected.
```

### 4. Treasury.sol

```
==== Dependence on predictable environment variable ====
SWC ID: 116
Severity: Low
Contract: Treasury
Function name: resetAnnualBudget()
PC address: 2893
Estimated Gas Usage: 1201 - 1296

A control flow decision is made based on The block.timestamp environment variable.

In file: src/treasury/Treasury.sol:202

  if (block.timestamp < yearStartTime + 365 days) {
      revert ProposalNotReady(yearStartTime + 365 days);
  }
```

### 5. AirdropVesting.sol

```
The analysis was completed successfully. No issues were detected.
```

### 6. FounderVesting.sol

```
==== Dependence on predictable environment variable ====
SWC ID: 116
Severity: Low
Contract: FounderVesting
Function name: constructor
PC address: 767
Estimated Gas Usage: 1343 - 4777

A control flow decision is made based on The block.timestamp environment variable.

In file: #utility.yul:77 (constructor timestamp validation)
```

### 7. LiquidityVesting.sol

```
==== Dependence on predictable environment variable ====
SWC ID: 116
Severity: Low
Contract: LiquidityVesting
Function name: vestedPercentage()
PC address: 790
Estimated Gas Usage: 173 - 268

A control flow decision is made based on The block.timestamp environment variable.

In file: src/vesting/LiquidityVesting.sol:94

  if (block.timestamp < cliffEnd) return 0
```

### 8. FounderFee.sol

```
The analysis was completed successfully. No issues were detected.
```

### 9. ManualPriceOracle.sol

```
==== Dependence on predictable environment variable ====
SWC ID: 116
Severity: Low
Contract: ManualPriceOracle
Function name: getPrice()
PC address: 1720
Estimated Gas Usage: 1202 - 1297

A control flow decision is made based on The block.timestamp environment variable.

In file: src/oracle/ManualPriceOracle.sol:101

  if (block.timestamp > _lastUpdated + maxStaleness) revert PriceStale()
```

### 10. Governance.sol

```
The analysis was completed successfully. No issues were detected.
```

### 11. IdentityGateway.sol

```
==== External Call To User-Supplied Address ====
SWC ID: 107
Severity: Low
Contract: IdentityGateway
Function name: registerAgentOn(address)
PC address: 1109
Estimated Gas Usage: 4620 - 39863

A call to a user-supplied address is executed.
An external message call to an address specified by the caller is executed.

In file: src/governance/IdentityGateway.sol:34

  IGovernance(governance).registerAgent(agent)
```

## Assessment

### SWC-116: Dependence on predictable environment variable (4 findings)

**Verdict: False positive / Known acceptable**

All four SWC-116 findings flag `block.timestamp` usage in time-based logic:

1. **Treasury.resetAnnualBudget()** - Uses `block.timestamp` to enforce a 365-day cooldown before budget reset. This is coarse-grained time gating (days/years), not precision-sensitive. A miner manipulating timestamp by +/-15 seconds has zero practical impact on a 365-day window.

2. **FounderVesting constructor** - Validates deployment timestamp parameters. Constructor runs once at deployment; miner manipulation of a few seconds is irrelevant for a vesting schedule measured in months.

3. **LiquidityVesting.vestedPercentage()** - Cliff-end check for vesting schedule. The cliff period is 6 months; +/-15 seconds of miner manipulation is negligible.

4. **ManualPriceOracle.getPrice()** - Staleness check ensuring price data is not too old. The `maxStaleness` parameter is set to hours; +/-15 seconds has no meaningful impact.

All four cases use `block.timestamp` for coarse time comparisons (hours/days/months/years). Per the project's own CLAUDE.md rules, `block.timestamp` is prohibited for "precise time judgment" but is acceptable for coarse-grained checks. These are all standard, accepted patterns in production Solidity.

**No action required.**

### SWC-107: External Call To User-Supplied Address (1 finding)

**Verdict: False positive**

Mythril flags `IGovernance(governance).registerAgent(agent)` in `IdentityGateway.registerAgentOn()` as a call to a "user-supplied address." However:

1. The `governance` address is an **immutable** variable set once in the constructor and cannot be changed afterward.
2. The function is protected by `onlyVerifier` modifier, restricting access to the authorized backend hot wallet only.
3. The `agent` parameter is passed **as an argument** to the trusted Governance contract, not used as a call target.
4. No state modifications occur after the external call (event emission is safe), so reentrancy is not a concern.

The `governance` address is not user-supplied at call time -- it is deployer-supplied at construction time and immutable thereafter.

**No action required.**

## Overall Conclusion

All 11 M1+M2 core contracts pass Mythril analysis with no real vulnerabilities detected. The 5 Low-severity findings are all false positives or known acceptable patterns:

- **0 High severity** findings
- **0 Medium severity** findings
- **5 Low severity** findings (all false positives / acceptable)
- **0 real vulnerabilities** requiring code changes

This result is consistent with the Slither and Aderyn reports from 2026-04-04, confirming a clean security posture across all three static/symbolic analysis tools.
