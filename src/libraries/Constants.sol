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
    uint256 constant LIQUIDITY_SEED_ALLOCATION = 15_000_000 * 1e18;
    uint256 constant LIQUIDITY_VESTING_ALLOCATION = 135_000_000 * 1e18;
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
    uint256 constant INITIAL_OPC_PRICE = 1e14; // $0.0001 in 18 decimals
    uint256 constant MAX_PRICE_DEVIATION = 5000; // 50%
    uint256 constant MAX_WEEKLY_DEVIATION = 20_000; // 200%
}
