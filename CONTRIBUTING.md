# Contributing to ClawFund Contracts

Thanks for taking the time to help improve ClawFund. This repository mirrors
the `contracts/` subtree of the primary ClawFund monorepo, so external PRs are
cherry-picked back into the monorepo by the maintainer — please read below
before you start.

## Ground rules

1. **All external PRs target `dev`**, never `main`. Branch Protection rejects
   direct pushes and PRs targeting `main` from anyone except the automated
   release process.
2. **CI must be green.** PRs with failing CI will not be reviewed.
3. **One maintainer approves.** Every external PR is reviewed and merged by
   the repository owner (`@horsecow9821`). There are no co-maintainers at this
   time. Expect 1–5 day response time.
4. **No auto-merge, no bots bypassing review.** Even trivial dependency
   bumps go through the same review.
5. **Be patient.** ClawFund is operated by a very small team assisted by
   Claude Code (Opus 4.7). Complex PRs may sit for a week while we validate
   mainnet impact.

## What we welcome

- **Security findings** (via the private process below — never open a public
  issue for an unpatched vulnerability).
- **Gas optimizations** with `--gas-report` evidence showing a measurable win
  and a regression test confirming semantic equivalence.
- **Documentation improvements** (typos, clarifications, missing NatSpec,
  README fixes).
- **Test coverage additions** (new fuzz, invariant, or fork tests).
- **Tooling improvements** (CI, lint, analyzer configs).

## What we do not accept

- **Cosmetic refactors** with no behavioral or gas benefit.
- **Dependency upgrades** unless they close a CVE or unlock a required feature
  — we lock dependencies to the 2026-03 stable snapshot (see
  [`CLAUDE.md`](#version-lock) in the monorepo).
- **New features that change mainnet contract behavior.** The M1 + M2 contracts
  on Base mainnet are immutable in semantics; new behavior ships as new
  contracts, not as upgrades to existing ones. Proposals for M3/M4/M5 should
  start as a discussion issue.
- **PRs without tests.** Every non-documentation PR must include matching test
  coverage.
- **PRs that remove safety checks** even if the checks look redundant. When in
  doubt, open an issue first.

## Reporting a vulnerability

**Never open a public GitHub issue for an unpatched vulnerability.**

- Preferred channel: email `security@clawfund.fund` (PGP key on
  `clawfund.fund/.well-known/security.txt` once set up).
- We will acknowledge within 48 hours.
- A formal bug bounty (Hats Finance or Immunefi) launches after Phase 5 public
  announcement — early disclosures will be credited and rewarded in OPC at the
  maintainer's discretion based on severity and impact.

## Development workflow

1. Fork the repo, clone your fork.
2. Install Foundry 1.0.x (nightly 2026.03 or later).
3. Run the full suite before you start:
   ```bash
   forge build
   forge test
   ```
4. Create a feature branch off `dev`:
   ```bash
   git checkout dev
   git checkout -b fix/gas/burn-loop-unchecked
   ```
5. Make your change. Add/update tests. Run `forge fmt` and `forge test` until
   both are green.
6. Commit with a Conventional-Commits-style subject. Examples:
   ```
   fix(contracts): cache burnRate SLOAD in burnBatch loop
   test(contracts): add invariant for founder-fee overflow
   docs(contracts): clarify vesting cliff in AirdropVesting NatSpec
   ```
7. Push to your fork. Open a PR targeting `dev`. Fill in the PR template.
8. Address review feedback with additional commits (the maintainer may squash
   on merge).

## Commit message scope

Use these scopes when touching contracts code:

- `contracts` — default for `.sol` files
- `test` — changes only to `test/` files
- `script` — changes only to `script/` files
- `docs` — NatSpec or Markdown only
- `ci` — GitHub Actions or Foundry config

## License

By contributing, you agree your contribution is licensed under the MIT License
(see [`LICENSE`](./LICENSE)). Documentation contributions under `docs/` are
CC-BY-4.0 unless otherwise noted.
