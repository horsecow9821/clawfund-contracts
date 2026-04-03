// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {IOPCToken} from "../../src/interfaces/IOPCToken.sol";
import {IFounderVesting} from "../../src/interfaces/IFounderVesting.sol";
import {ILiquidityVesting} from "../../src/interfaces/ILiquidityVesting.sol";
import {IFundIsolation} from "../../src/interfaces/IFundIsolation.sol";
import {IBurnManager} from "../../src/interfaces/IBurnManager.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {IFounderFee} from "../../src/interfaces/IFounderFee.sol";
import {ITreasury} from "../../src/interfaces/ITreasury.sol";
import {IAirdropVesting} from "../../src/interfaces/IAirdropVesting.sol";

/// @title M1Verification - Fork-based verification of all M1 deployed contracts on Base Sepolia
/// @notice Forks Base Sepolia and asserts that every M1 contract has the correct on-chain state.
///         Run with: forge test --match-contract M1Verification --fork-url https://sepolia.base.org -vvv
contract M1Verification is Test {
    // ============ Deployed Contract Addresses ============
    address constant OPC_TOKEN = 0xcdCF37eEd3f1966262f51372acd0ee0e4d9808a6;
    address constant FOUNDER_VESTING = 0xcd4Fb1F9e589FaAa548Ad030744EbD823F0335c8;
    address constant LIQUIDITY_VESTING = 0x9252c2C3c16122Ff6Ed918C2DDb0Db6B563bc87A;
    address constant FUND_ISOLATION = 0x51F002BcbDBc013161812d7E47539F2119eC6af4;
    address constant BURN_MANAGER = 0x5b53e27a2069d4ac529bfb231A58e82424641BfC;
    address constant MANUAL_PRICE_ORACLE = 0x3F3fC0A0F267f1B053A17f57557f3020503bA0d6;
    address constant FOUNDER_FEE = 0x07D0b52f7A33B82E549005DCaE970193B023975e;
    address constant TREASURY = 0x32362B9373B395834211c451480a90eE852c5aD2;
    address constant AIRDROP_VESTING = 0x2B1FeA9f41604695EA9Ae2981D42e28099F3A204;
    address constant GOVERNANCE = 0xb6F7B3d05958b7D9cb4Dc3dfe5d8E4e70Cc14100;
    address constant IDENTITY_GATEWAY = 0x9493ac82942F27f70f3f8697b5efbE4a4cd02844;

    // ============ Wallet Addresses ============
    address constant COLD_WALLET = 0x3829E2DBcD1044C044E9E6d03C31c8b3Fd924DdC;
    address constant HOT_WALLET = 0x8bD01d1b713a9556C5DE7C814423baa0Ffc8425e;

    // ============ Token Constants ============
    uint256 constant TOTAL_SUPPLY = 1_000_000_000e18;
    uint256 constant FOUNDER_ALLOCATION = 100_000_000e18;
    uint256 constant LIQUIDITY_VESTING_ALLOCATION = 135_000_000e18;
    uint256 constant FUND_ISOLATION_TOTAL = 765_000_000e18;
    uint256 constant INITIAL_OPC_PRICE = 1e14;
    uint256 constant BURN_RATE_TIER_0 = 1000;

    // ============ Pool IDs (keccak256(abi.encodePacked(name))) ============
    bytes32 constant TREASURY_POOL_ID = keccak256(abi.encodePacked("M1_Treasury"));
    bytes32 constant AIRDROP_POOL_ID = keccak256(abi.encodePacked("Growth_Airdrop"));
    bytes32 constant PROMOTION_POOL_ID = keccak256(abi.encodePacked("Growth_Promotion"));
    bytes32 constant MARKETING_POOL_ID = keccak256(abi.encodePacked("Growth_Marketing"));
    bytes32 constant LIQUIDITY_POOL_ID = keccak256(abi.encodePacked("Liquidity_Pool"));
    bytes32 constant RESERVE_POOL_ID = keccak256(abi.encodePacked("Reserve_Pool"));

    // ============ Expected Pool Balances ============
    uint256 constant TREASURY_POOL_BALANCE = 300_000_000e18;
    uint256 constant AIRDROP_POOL_BALANCE = 150_000_000e18;
    uint256 constant PROMOTION_POOL_BALANCE = 50_000_000e18;
    uint256 constant MARKETING_POOL_BALANCE = 50_000_000e18;
    uint256 constant LIQUIDITY_POOL_BALANCE = 15_000_000e18;
    uint256 constant RESERVE_POOL_BALANCE = 200_000_000e18;

    // ============ Airdrop Tier Constants ============
    uint256 constant AIRDROP_TIER_0_AMOUNT = 50_000e18;
    uint256 constant AIRDROP_TIER_0_CAPACITY = 100;
    uint256 constant AIRDROP_TIER_1_AMOUNT = 20_000e18;
    uint256 constant AIRDROP_TIER_1_CAPACITY = 900;
    uint256 constant AIRDROP_TIER_2_AMOUNT = 5_000e18;
    uint256 constant AIRDROP_TIER_2_CAPACITY = 9_000;

    // ============ Time Tolerances ============
    uint256 constant TWO_DAYS = 2 days;

    // ============ Typed Contract References ============
    IOPCToken internal opcToken = IOPCToken(OPC_TOKEN);
    IFounderVesting internal founderVesting = IFounderVesting(FOUNDER_VESTING);
    ILiquidityVesting internal liquidityVesting = ILiquidityVesting(LIQUIDITY_VESTING);
    IFundIsolation internal fundIsolation = IFundIsolation(FUND_ISOLATION);
    IBurnManager internal burnManager = IBurnManager(BURN_MANAGER);
    IFounderFee internal founderFee = IFounderFee(FOUNDER_FEE);
    ITreasury internal treasury = ITreasury(TREASURY);
    IAirdropVesting internal airdropVesting = IAirdropVesting(AIRDROP_VESTING);

    // ============ Ownable interface for UUPS ownership checks ============
    // OwnableUpgradeable exposes owner() as a public function
    // We use a minimal interface to call it on proxy addresses

    // ====================================================================
    // Setup: Skip when no fork URL is available
    // ====================================================================

    function setUp() public {
        string memory rpcUrl;
        try vm.envString("BASE_SEPOLIA_RPC") returns (string memory url) {
            rpcUrl = url;
        } catch {
            vm.skip(true);
            return;
        }
        if (bytes(rpcUrl).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpcUrl);
    }

    // ====================================================================
    // Test 01: Total Supply == 1B
    // ====================================================================

    /// @notice Verify OPCToken total supply equals 1 billion (1e27)
    function test_M1_01_totalSupply() public view {
        uint256 supply = opcToken.totalSupply();
        assertEq(supply, TOTAL_SUPPLY, "OPCToken totalSupply should be 1B");
    }

    // ====================================================================
    // Test 02: FounderVesting Balance == 100M
    // ====================================================================

    /// @notice Verify FounderVesting contract holds 100M OPC tokens
    function test_M1_02_founderVestingBalance() public view {
        uint256 balance = opcToken.balanceOf(FOUNDER_VESTING);
        assertEq(balance, FOUNDER_ALLOCATION, "FounderVesting should hold 100M OPC");
    }

    // ====================================================================
    // Test 03: LiquidityVesting Balance == 135M
    // ====================================================================

    /// @notice Verify LiquidityVesting contract holds 135M OPC tokens
    function test_M1_03_liquidityVestingBalance() public view {
        uint256 balance = opcToken.balanceOf(LIQUIDITY_VESTING);
        assertEq(balance, LIQUIDITY_VESTING_ALLOCATION, "LiquidityVesting should hold 135M OPC");
    }

    // ====================================================================
    // Test 04: FundIsolation Balance == 765M
    // ====================================================================

    /// @notice Verify FundIsolation contract holds 765M OPC (sum of all 6 funded pools)
    function test_M1_04_fundIsolationBalance() public view {
        uint256 balance = opcToken.balanceOf(FUND_ISOLATION);
        assertEq(balance, FUND_ISOLATION_TOTAL, "FundIsolation should hold 765M OPC");
    }

    // ====================================================================
    // Test 05: Deployer (Hot Wallet) Holds 0 OPC
    // ====================================================================

    /// @notice Verify the deployer hot wallet holds zero OPC after distribution
    function test_M1_05_deployerZeroBalance() public view {
        uint256 balance = opcToken.balanceOf(HOT_WALLET);
        assertEq(balance, 0, "Deployer hot wallet should hold 0 OPC");
    }

    // ====================================================================
    // Test 06: FounderVesting Beneficiary == Cold Wallet
    // ====================================================================

    /// @notice Verify FounderVesting beneficiary is the founder cold wallet
    function test_M1_06_founderVestingBeneficiary() public view {
        address beneficiary = founderVesting.beneficiary();
        assertEq(beneficiary, COLD_WALLET, "FounderVesting beneficiary should be cold wallet");
    }

    // ====================================================================
    // Test 07: FounderVesting Cliff End ~ Deployment + 365 Days
    // ====================================================================

    /// @notice Verify FounderVesting cliff end is approximately 365 days after deployment.
    ///         Deployment was around March 2026, so cliff end should be around March 2027.
    ///         We check that cliffEnd is within [startTime + 365 days - 2 days, startTime + 365 days + 2 days].
    function test_M1_07_founderVestingCliff() public view {
        uint256 start = founderVesting.startTime();
        uint256 cliff = founderVesting.cliffEnd();
        uint256 expected = start + 365 days;

        assertGt(cliff, expected - TWO_DAYS, "FounderVesting cliffEnd should be >= startTime + 363 days");
        assertLt(cliff, expected + TWO_DAYS, "FounderVesting cliffEnd should be <= startTime + 367 days");
    }

    // ====================================================================
    // Test 08: LiquidityVesting Cliff End ~ Deployment + 180 Days
    // ====================================================================

    /// @notice Verify LiquidityVesting cliff end is approximately 180 days after deployment.
    ///         We check that cliffEnd is within [startTime + 180 days - 2 days, startTime + 180 days + 2 days].
    function test_M1_08_liquidityVestingCliff() public view {
        uint256 start = liquidityVesting.startTime();
        uint256 cliff = liquidityVesting.cliffEnd();
        uint256 expected = start + 180 days;

        assertGt(cliff, expected - TWO_DAYS, "LiquidityVesting cliffEnd should be >= startTime + 178 days");
        assertLt(cliff, expected + TWO_DAYS, "LiquidityVesting cliffEnd should be <= startTime + 182 days");
    }

    // ====================================================================
    // Test 09: BurnManager Current Burn Rate == 1000 (10%)
    // ====================================================================

    /// @notice Verify initial burn rate is Tier 0 (1000 = 10%) since no burns have occurred
    function test_M1_09_burnRate() public view {
        uint256 rate = burnManager.getCurrentBurnRate();
        assertEq(rate, BURN_RATE_TIER_0, "BurnManager burn rate should be 1000 (Tier 0, 10%)");
    }

    // ====================================================================
    // Test 10: Oracle Price == 1e14 ($0.0001)
    // ====================================================================

    /// @notice Verify ManualPriceOracle reports the initial OPC price.
    ///         Uses currentPrice() as a fallback if getPrice() reverts due to staleness.
    function test_M1_10_oraclePrice() public view {
        // ManualPriceOracle.currentPrice() is a public state variable that never reverts
        uint256 price = _getOraclePrice();
        assertEq(price, INITIAL_OPC_PRICE, "Oracle price should be 1e14 ($0.0001)");
    }

    // ====================================================================
    // Test 11: FounderFee Hot Wallet == Hot Wallet Address
    // ====================================================================

    /// @notice Verify FounderFee FOUNDER_HOT_WALLET is the correct hot wallet
    function test_M1_11_founderFeeHotWallet() public view {
        address hotWallet = founderFee.FOUNDER_HOT_WALLET();
        assertEq(hotWallet, HOT_WALLET, "FounderFee hot wallet should be the deployer hot wallet");
    }

    // ====================================================================
    // Test 12: FundIsolation Pool Balances Match Expected Amounts
    // ====================================================================

    /// @notice Verify all 6 funded FundIsolation pools have the correct balances
    function test_M1_12_fundIsolationPoolBalances() public view {
        assertEq(
            fundIsolation.getPoolBalance(TREASURY_POOL_ID),
            TREASURY_POOL_BALANCE,
            "Treasury pool should hold 300M OPC"
        );
        assertEq(
            fundIsolation.getPoolBalance(AIRDROP_POOL_ID),
            AIRDROP_POOL_BALANCE,
            "Airdrop pool should hold 150M OPC"
        );
        assertEq(
            fundIsolation.getPoolBalance(PROMOTION_POOL_ID),
            PROMOTION_POOL_BALANCE,
            "Promotion pool should hold 50M OPC"
        );
        assertEq(
            fundIsolation.getPoolBalance(MARKETING_POOL_ID),
            MARKETING_POOL_BALANCE,
            "Marketing pool should hold 50M OPC"
        );
        assertEq(
            fundIsolation.getPoolBalance(LIQUIDITY_POOL_ID),
            LIQUIDITY_POOL_BALANCE,
            "Liquidity pool should hold 15M OPC"
        );
        assertEq(
            fundIsolation.getPoolBalance(RESERVE_POOL_ID),
            RESERVE_POOL_BALANCE,
            "Reserve pool should hold 200M OPC"
        );

        // Verify sum of all pool balances equals FundIsolation total token balance
        uint256 poolSum = TREASURY_POOL_BALANCE + AIRDROP_POOL_BALANCE + PROMOTION_POOL_BALANCE
            + MARKETING_POOL_BALANCE + LIQUIDITY_POOL_BALANCE + RESERVE_POOL_BALANCE;
        assertEq(poolSum, FUND_ISOLATION_TOTAL, "Sum of pool balances should equal 765M OPC");
    }

    // ====================================================================
    // Test 13: UUPS Contract Ownership == Hot Wallet (Multisig)
    // ====================================================================

    /// @notice Verify all UUPS-upgradeable contracts are owned by the hot wallet (deployer/multisig).
    ///         BurnManager, FundIsolation, Treasury, AirdropVesting are UUPS proxies whose
    ///         owner() is set to msg.sender during initialize() (the deployer hot wallet).
    function test_M1_13_uupsOwnership() public view {
        // BurnManager
        address burnManagerOwner = _getOwner(BURN_MANAGER);
        assertEq(burnManagerOwner, HOT_WALLET, "BurnManager owner should be hot wallet");

        // FundIsolation
        address fundIsolationOwner = _getOwner(FUND_ISOLATION);
        assertEq(fundIsolationOwner, HOT_WALLET, "FundIsolation owner should be hot wallet");

        // Treasury
        address treasuryOwner = _getOwner(TREASURY);
        assertEq(treasuryOwner, HOT_WALLET, "Treasury owner should be hot wallet");

        // AirdropVesting
        address airdropVestingOwner = _getOwner(AIRDROP_VESTING);
        assertEq(airdropVestingOwner, HOT_WALLET, "AirdropVesting owner should be hot wallet");
    }

    // ====================================================================
    // Test 14: AirdropVesting 3 Tiers Configured Correctly
    // ====================================================================

    /// @notice Verify all 3 airdrop tiers have correct amountPerRecipient and maxRecipients
    function test_M1_14_airdropTierConfig() public view {
        // Tier 0: 50,000 OPC per recipient, 100 max recipients
        IAirdropVesting.TierInfo memory tier0 = airdropVesting.getTierInfo(0);
        assertEq(tier0.amountPerRecipient, AIRDROP_TIER_0_AMOUNT, "Tier 0 amountPerRecipient should be 50,000 OPC");
        assertEq(tier0.maxRecipients, AIRDROP_TIER_0_CAPACITY, "Tier 0 maxRecipients should be 100");

        // Tier 1: 20,000 OPC per recipient, 900 max recipients
        IAirdropVesting.TierInfo memory tier1 = airdropVesting.getTierInfo(1);
        assertEq(tier1.amountPerRecipient, AIRDROP_TIER_1_AMOUNT, "Tier 1 amountPerRecipient should be 20,000 OPC");
        assertEq(tier1.maxRecipients, AIRDROP_TIER_1_CAPACITY, "Tier 1 maxRecipients should be 900");

        // Tier 2: 5,000 OPC per recipient, 9,000 max recipients
        IAirdropVesting.TierInfo memory tier2 = airdropVesting.getTierInfo(2);
        assertEq(tier2.amountPerRecipient, AIRDROP_TIER_2_AMOUNT, "Tier 2 amountPerRecipient should be 5,000 OPC");
        assertEq(tier2.maxRecipients, AIRDROP_TIER_2_CAPACITY, "Tier 2 maxRecipients should be 9,000");
    }

    // ====================================================================
    // Internal Helpers
    // ====================================================================

    /// @notice Read the oracle price, falling back to currentPrice() if getPrice() reverts due to staleness
    /// @return price The current OPC/USD price (18 decimals)
    function _getOraclePrice() internal view returns (uint256 price) {
        // Try getPrice() first; it reverts with PriceStale() if the price is stale
        try IPriceOracle(MANUAL_PRICE_ORACLE).getPrice() returns (uint256 p) {
            return p;
        } catch {
            // Fallback: read the public currentPrice storage variable directly
            // ManualPriceOracle.currentPrice() is a public uint256 that never reverts
            (bool success, bytes memory data) =
                MANUAL_PRICE_ORACLE.staticcall(abi.encodeWithSignature("currentPrice()"));
            require(success, "Failed to read currentPrice()");
            return abi.decode(data, (uint256));
        }
    }

    /// @notice Read owner() from an OwnableUpgradeable contract via low-level staticcall
    /// @param target The proxy contract address
    /// @return ownerAddr The owner address
    function _getOwner(address target) internal view returns (address ownerAddr) {
        (bool success, bytes memory data) = target.staticcall(abi.encodeWithSignature("owner()"));
        require(success, "Failed to read owner()");
        return abi.decode(data, (address));
    }
}
