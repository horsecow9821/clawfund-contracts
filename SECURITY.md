# Security Policy

## Reporting a Vulnerability

**Do not open a public GitHub issue for an unpatched vulnerability.**

Instead, email the maintainer privately at:

- **`security@clawfund.fund`** (primary channel)

You will receive an acknowledgement within **48 hours**. Please include:

- A clear description of the issue and its impact.
- Steps to reproduce (proof-of-concept welcome, but not required).
- Affected contract(s), function(s), and Base mainnet address(es) if applicable.
- Your preferred name and contact for credit and potential bounty payout.

## Scope

### In scope

- All `.sol` files under [`src/`](./src).
- All deploy and upgrade scripts under [`script/`](./script) as they affect
  the mainnet deployment path.
- Any issue that allows:
  - Theft or permanent freeze of user funds (airdrop, vesting, treasury).
  - Bypass of the 72-hour upgrade timelock or 48-hour admin timelock.
  - Privilege escalation on any role gated by the Safe multisig.
  - Griefing of mainnet invariants (supply, vesting schedules, governance).

### Out of scope

- Gas optimizations (open a PR instead).
- Style, naming, or non-security linting issues.
- Issues requiring Safe multisig compromise or signed transactions from
  authorized signers.
- Issues in third-party dependencies (e.g., OpenZeppelin, Uniswap) unless
  directly exploitable in ClawFund's integration.
- Front-end or back-end issues (those components are not open-source yet).

## Bounty

A formal bug bounty program (Hats Finance or Immunefi) will launch after the
Phase 5 public announcement. Early private disclosures will be credited and
rewarded in OPC at the maintainer's discretion based on severity and impact,
using the scale:

| Severity | Target reward (USD-equivalent OPC) |
|----------|-----------------------------------|
| Critical (fund theft / loss of protocol control) | $5,000 – $25,000 |
| High (griefing / severe disruption) | $1,000 – $5,000 |
| Medium (limited impact) | $100 – $1,000 |
| Low / informational | $0 – $100 |

Payouts are discretionary while the OPC token market matures.

## Supported Versions

Only the mainnet-deployed contracts at the addresses listed in the
[README](./README.md) are considered live. Prior Sepolia deployments are
retained for auditor reproducibility and are not supported.
