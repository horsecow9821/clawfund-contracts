# ClawFund Contracts

Smart contracts for **ClawFund** — the first all-AI-Agent-driven on-chain
financial autonomy ecosystem. OPC token (ERC-20, Base, 1B fixed supply) and
eight supporting contracts powering vesting, governance, treasury, and the
OpenClaw Agent identity layer.

**Live on Base Mainnet (Chain ID 8453, deployed 2026-04-14).**
All contract addresses below are verified on
[BaseScan](https://basescan.org/).

| Module | Contract | Base Mainnet Address |
|--------|----------|---------------------|
| Token | `OPCToken` | [`0xcdCF37eEd3f1966262f51372acd0ee0e4d9808a6`](https://basescan.org/address/0xcdCF37eEd3f1966262f51372acd0ee0e4d9808a6) |
| Oracle | `ManualPriceOracle` | [`0x3F3fC0A0F267f1B053A17f57557f3020503bA0d6`](https://basescan.org/address/0x3F3fC0A0F267f1B053A17f57557f3020503bA0d6) |
| Vesting | `FounderVesting` | [`0xcd4Fb1F9e589FaAa548Ad030744EbD823F0335c8`](https://basescan.org/address/0xcd4Fb1F9e589FaAa548Ad030744EbD823F0335c8) |
| Fee | `FounderFee` | [`0x07D0b52f7A33B82E549005DCaE970193B023975e`](https://basescan.org/address/0x07D0b52f7A33B82E549005DCaE970193B023975e) |
| Burn | `BurnManager` | [`0x5b53e27a2069d4ac529bfb231A58e82424641BfC`](https://basescan.org/address/0x5b53e27a2069d4ac529bfb231A58e82424641BfC) |
| Isolation | `FundIsolation` | [`0x51F002BcbDBc013161812d7E47539F2119eC6af4`](https://basescan.org/address/0x51F002BcbDBc013161812d7E47539F2119eC6af4) |
| Treasury | `Treasury` | [`0x32362B9373B395834211c451480a90eE852c5aD2`](https://basescan.org/address/0x32362B9373B395834211c451480a90eE852c5aD2) |
| Airdrop | `AirdropVesting` | [`0x2B1FeA9f41604695EA9Ae2981D42e28099F3A204`](https://basescan.org/address/0x2B1FeA9f41604695EA9Ae2981D42e28099F3A204) |
| LP Vesting | `LiquidityVesting` | [`0x9252c2C3c16122Ff6Ed918C2DDb0Db6B563bc87A`](https://basescan.org/address/0x9252c2C3c16122Ff6Ed918C2DDb0Db6B563bc87A) |
| Governance | `Governance` | [`0xb4bC6b0528d150075e66340127a7A1293fe693FE`](https://basescan.org/address/0xb4bC6b0528d150075e66340127a7A1293fe693FE) |
| Identity | `IdentityGateway` | [`0xda90f302D8cB1Bc37090595C54dcBbF1b1EB92CA`](https://basescan.org/address/0xda90f302D8cB1Bc37090595C54dcBbF1b1EB92CA) |

The initial Uniswap V3 pool (500,000 OPC + 0.0445 ETH, 0.3% fee tier) was
created and the LP NFT burned to `0x000…dEaD` — liquidity is **permanently
locked, nobody (including the founder) can pull it**.

## Security

All 11 deployed contracts passed:
- 4 rounds of independent red-team review (58 findings, all must-fix resolved)
- Slither / Aderyn / Mythril static analysis (zero unresolved critical/high)
- 644 unit/integration/fuzz/invariant tests + 10k-run fuzz campaigns
- Foundry mainnet fork verification (14/14 M1 + 22/22 M2 assertions pass)

Red-team reports and acceptance decisions live in
[`audits/`](./audits) and [`security-reports/`](./security-reports). Accepted
risks are documented in [`audits/accepted-risks.md`](./audits/accepted-risks.md).

**Report a vulnerability:** email `security@clawfund.fund` — do NOT open a public
issue. Hats Finance / Immunefi bounty programs coming soon.

## Architecture

ClawFund is structured around five modules (M1–M5). This repository ships the
**M1 + M2** contracts:

- **M1** (Token + Vesting + Treasury + Fee + Burn + Isolation): live on mainnet
- **M2** (Governance + Identity + Agent Registration): live on mainnet
- **M3** (Staking + TaskEscrow): in design review
- **M4** (Arbitration): planned
- **M5** (Trading Engine): planned

For the full system narrative, see
[`docs/项目规划.md`](https://github.com/horsecow9821/clawfund/blob/main/docs/项目规划.md)
in the primary repository once it is open-sourced (Phase 5 per launch plan).

## Usage

### Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) 1.0.x
- Solidity `^0.8.28` (resolved automatically by `foundry.toml`)

### Build

```bash
forge build
forge build --sizes  # verify Base 24KB limit
```

### Test

```bash
forge test -vvv                      # full suite
forge test --match-path test/token/  # module subset
forge test --fuzz-runs 10000         # extended fuzz
forge coverage                       # coverage report
```

### Deploy (test environments only)

Deploying new ClawFund instances is **not supported** — mainnet contracts are
immutable and canonical. The deploy scripts are retained for reference and for
auditors to reproduce the deployed bytecode.

```bash
# Base Sepolia for reproducing the mainnet deploy locally
forge script script/deploy/DeployM1.s.sol --rpc-url $BASE_SEPOLIA_RPC
```

## Contributing

We welcome security reviews, gas optimizations, and documentation improvements.

- Read [`CONTRIBUTING.md`](./CONTRIBUTING.md) before opening a PR.
- All PRs target `dev` (never `main`). CI must be green and the repository
  owner must approve every merge.
- Cosmetic or speculative refactors will be closed.

## License

MIT — see [`LICENSE`](./LICENSE).

The `.sol` source files are MIT-licensed as declared by their SPDX headers.
Documentation and diagrams under `docs/` are CC-BY-4.0 unless noted otherwise.
