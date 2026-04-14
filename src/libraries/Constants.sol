// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

library Constants {
    uint256 constant TOTAL_SUPPLY = 1_000_000_000 * 1e18;
    uint256 constant BASIS_POINTS = 10_000;
    address constant BURN_ADDRESS = 0x000000000000000000000000000000000000dEaD;

    // Distribution amounts
    uint256 constant FOUNDER_ALLOCATION = 100_000_000 * 1e18;
    uint256 constant TREASURY_ALLOCATION = 300_000_000 * 1e18;
    uint256 constant AIRDROP_ALLOCATION = 150_000_000 * 1e18;
    uint256 constant PROMOTION_ALLOCATION = 50_000_000 * 1e18;
    uint256 constant MARKETING_ALLOCATION = 50_000_000 * 1e18;
    // Initial DEX liquidity: 0.05% (500K OPC) sent to Safe multisig for Uniswap V3 seeding
    uint256 constant LIQUIDITY_SEED_ALLOCATION = 500_000 * 1e18;
    // Remaining 14.95% (149.5M OPC) locked in LiquidityVesting (3-month cliff + 6-month linear)
    uint256 constant LIQUIDITY_VESTING_ALLOCATION = 149_500_000 * 1e18;
    uint256 constant RESERVE_ALLOCATION = 200_000_000 * 1e18;

    // Burn tiers (circulating supply thresholds)
    uint256 constant BURN_TIER_0_THRESHOLD = 900_000_000 * 1e18;
    uint256 constant BURN_TIER_1_THRESHOLD = 700_000_000 * 1e18;
    uint256 constant BURN_TIER_2_THRESHOLD = 500_000_000 * 1e18;
    uint256 constant BURN_TIER_3_THRESHOLD = 200_000_000 * 1e18;

    uint256 constant BURN_RATE_TIER_0 = 1000; // 10%
    uint256 constant BURN_RATE_TIER_1 = 500;  // 5%
    uint256 constant BURN_RATE_TIER_2 = 200;  // 2%
    uint256 constant BURN_RATE_TIER_3 = 100;  // 1%
    uint256 constant BURN_RATE_TIER_4 = 10;   // 0.1%
    uint256 constant MIN_BURN_RATE = 10;      // 0.1% floor

    // Airdrop tiers
    uint256 constant AIRDROP_TIER_0_AMOUNT = 50_000 * 1e18;
    uint256 constant AIRDROP_TIER_0_CAPACITY = 100;
    uint256 constant AIRDROP_TIER_1_AMOUNT = 20_000 * 1e18;
    uint256 constant AIRDROP_TIER_1_CAPACITY = 900;
    uint256 constant AIRDROP_TIER_2_AMOUNT = 5_000 * 1e18;
    uint256 constant AIRDROP_TIER_2_CAPACITY = 9_000;

    // Airdrop release phases (basis points)
    uint256 constant AIRDROP_INSTANT_RELEASE = 2000;  // 20%
    uint256 constant AIRDROP_VOTING_RELEASE = 3000;   // 30%
    uint256 constant AIRDROP_ACTIVE_RELEASE = 5000;   // 50%
    uint256 constant AIRDROP_REQUIRED_VOTES = 3;
    uint256 constant AIRDROP_REQUIRED_ACTIVE_DAYS = 30;

    // Treasury
    uint256 constant MAX_ANNUAL_RELEASE_RATE = 500; // 5% in basis points

    // Oracle
    uint256 constant INITIAL_OPC_PRICE = 2e14; // $0.0002 in 18 decimals (matches 500K OPC + $100 ETH initial Uniswap V3 pool)
    uint256 constant MAX_PRICE_DEVIATION = 5000; // 50%
    uint256 constant MAX_WEEKLY_DEVIATION = 20_000; // 200%

    // ============ M2: Governance Constants ============

    // Quorum & Voting
    uint256 constant QUORUM_BPS = 2_000;           // 20% for general proposals
    uint256 constant UPGRADE_QUORUM_BPS = 1_000;   // 10% for contract upgrades
    uint256 constant SUPERMAJORITY_BPS = 6_667;     // ≈66.67% for upgrades

    // Timing (mainnet values)
    uint256 constant REGISTRATION_COOLDOWN = 3 days;
    uint256 constant EXTENSION_PERIOD = 24 hours;
    uint256 constant MAX_EXTENSIONS = 2;

    // Timelocks
    uint256 constant PARAM_CHANGE_TIMELOCK = 24 hours;
    uint256 constant CONTRACT_UPGRADE_TIMELOCK = 72 hours;
    uint256 constant CROSS_POOL_TRANSFER_TIMELOCK = 48 hours;
    uint256 constant GENERAL_TIMELOCK = 24 hours;
    uint256 constant GOVERNANCE_SELF_UPGRADE_MIN_TIMELOCK = 14 days;
    uint256 constant DISCUSSION_PERIOD = 7 days;

    // Voting round params
    uint256 constant TOP_N = 5;
    uint256 constant MIN_PARTICIPANTS = 50;
    uint256 constant MAX_ASSET_NAME_LENGTH = 32;
    uint256 constant MAX_UNIQUE_ASSETS = 200;
    uint256 constant MAX_POSITION_BPS = 10_000;     // 100%

    // Proposal voting durations
    uint256 constant PROPOSAL_COMMIT_DURATION = 3 days;
    uint256 constant PROPOSAL_REVEAL_DURATION = 2 days;
}
