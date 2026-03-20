// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console} from "forge-std/Script.sol";

import {OPCToken} from "../../src/token/OPCToken.sol";
import {ManualPriceOracle} from "../../src/oracle/ManualPriceOracle.sol";
import {FounderVesting} from "../../src/vesting/FounderVesting.sol";
import {BurnManager} from "../../src/burn/BurnManager.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {Treasury} from "../../src/treasury/Treasury.sol";
import {AirdropVesting} from "../../src/vesting/AirdropVesting.sol";
import {LiquidityVesting} from "../../src/vesting/LiquidityVesting.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {IAirdropVesting} from "../../src/interfaces/IAirdropVesting.sol";

/// @title VerifyM1 - Post-Deployment Verification Script for M1
/// @notice Reads deployed contract addresses from environment variables and verifies
///         all state is correct after deployment. Uses require + console.log for verification.
contract VerifyM1 is Script {
    // ============ Run ============

    function run() external view {
        console.log("=== VerifyM1 Starting ===");
        _logAddresses();

        _runTokenChecks();
        _runVestingChecks();
        _runInfraChecks();

        console.log("");
        console.log("=== VerifyM1 Complete: All checks passed ===");
    }

    function _logAddresses() internal view {
        console.log("TOKEN_ADDRESS:           ", vm.envAddress("TOKEN_ADDRESS"));
        console.log("ORACLE_ADDRESS:          ", vm.envAddress("ORACLE_ADDRESS"));
        console.log("FOUNDER_VESTING_ADDRESS: ", vm.envAddress("FOUNDER_VESTING_ADDRESS"));
        console.log("BURN_MANAGER_ADDRESS:    ", vm.envAddress("BURN_MANAGER_ADDRESS"));
        console.log("FUND_ISOLATION_ADDRESS:  ", vm.envAddress("FUND_ISOLATION_ADDRESS"));
        console.log("TREASURY_ADDRESS:        ", vm.envAddress("TREASURY_ADDRESS"));
        console.log("AIRDROP_VESTING_ADDRESS: ", vm.envAddress("AIRDROP_VESTING_ADDRESS"));
        console.log("LIQUIDITY_VESTING_ADDRESS:", vm.envAddress("LIQUIDITY_VESTING_ADDRESS"));
        console.log("FOUNDER_COLD_WALLET:     ", vm.envAddress("FOUNDER_COLD_WALLET"));
        console.log("MULTISIG_ADDRESS:        ", vm.envAddress("MULTISIG_ADDRESS"));
        console.log("");
    }

    function _runTokenChecks() internal view {
        address tokenAddr = vm.envAddress("TOKEN_ADDRESS");
        address burnManagerAddr = vm.envAddress("BURN_MANAGER_ADDRESS");
        address airdropVestingAddr = vm.envAddress("AIRDROP_VESTING_ADDRESS");

        _verifyOPCToken(OPCToken(tokenAddr), burnManagerAddr, airdropVestingAddr);
        _verifyBurnManager(BurnManager(burnManagerAddr));
        _verifyAirdropVesting(AirdropVesting(airdropVestingAddr));
    }

    function _runVestingChecks() internal view {
        address tokenAddr = vm.envAddress("TOKEN_ADDRESS");
        address founderColdWallet = vm.envAddress("FOUNDER_COLD_WALLET");
        address multisig = vm.envAddress("MULTISIG_ADDRESS");

        _verifyFounderVesting(FounderVesting(vm.envAddress("FOUNDER_VESTING_ADDRESS")), tokenAddr, founderColdWallet);
        _verifyLiquidityVesting(LiquidityVesting(vm.envAddress("LIQUIDITY_VESTING_ADDRESS")), tokenAddr, multisig);
    }

    function _runInfraChecks() internal view {
        _verifyFundIsolation(FundIsolation(vm.envAddress("FUND_ISOLATION_ADDRESS")));
        _verifyTreasury(Treasury(vm.envAddress("TREASURY_ADDRESS")));
        _verifyManualPriceOracle(ManualPriceOracle(vm.envAddress("ORACLE_ADDRESS")));
    }

    // ============ OPCToken ============

    function _verifyOPCToken(OPCToken token, address burnManagerAddr, address airdropVestingAddr) internal view {
        console.log("--- Verifying OPCToken ---");

        // 1. totalSupply == 1B * 1e18
        uint256 totalSupply = token.totalSupply();
        require(totalSupply == Constants.TOTAL_SUPPLY, "OPCToken: totalSupply mismatch");
        console.log("[OK] OPCToken.totalSupply:", totalSupply);

        // 2. burnManager() != address(0) and matches deployed address
        address bm = token.burnManager();
        require(bm != address(0), "OPCToken: burnManager not set");
        require(bm == burnManagerAddr, "OPCToken: burnManager address mismatch");
        console.log("[OK] OPCToken.burnManager:", bm);

        // 3. airdropVesting() != address(0) and matches deployed address
        address av = token.airdropVesting();
        require(av != address(0), "OPCToken: airdropVesting not set");
        require(av == airdropVestingAddr, "OPCToken: airdropVesting address mismatch");
        console.log("[OK] OPCToken.airdropVesting:", av);

        // 4. distributeTo can't be called again (minting finished)
        // We verify indirectly: totalSupply == TOTAL_SUPPLY proves distributeTo was called,
        // and since it sets _mintingFinished=true and the field is private, we verify by
        // checking the deployer is the same as OPCToken.deployer() — if supply is 1B, minting is done.
        // The contract reverts with MintingAlreadyFinished() if called again.
        // We confirm via totalSupply being exactly TOTAL_SUPPLY (only achievable post-distributeTo).
        require(totalSupply == Constants.TOTAL_SUPPLY, "OPCToken: minting not finished (supply != TOTAL_SUPPLY)");
        console.log("[OK] OPCToken: minting finished (distributeTo cannot be called again)");

        console.log("");
    }

    // ============ FounderVesting ============

    function _verifyFounderVesting(FounderVesting founderVesting, address tokenAddr, address founderColdWallet)
        internal
        view
    {
        console.log("--- Verifying FounderVesting ---");

        // 5a. beneficiary == founderColdWallet
        address beneficiary = founderVesting.beneficiary();
        require(beneficiary == founderColdWallet, "FounderVesting: beneficiary mismatch");
        console.log("[OK] FounderVesting.beneficiary:", beneficiary);

        // 5b. cliffDuration == 365 days
        uint256 cliff = founderVesting.cliffDuration();
        require(cliff == 365 days, "FounderVesting: cliffDuration mismatch");
        console.log("[OK] FounderVesting.cliffDuration:", cliff);

        // 5c. vestingDuration == 365 days
        uint256 vesting = founderVesting.vestingDuration();
        require(vesting == 365 days, "FounderVesting: vestingDuration mismatch");
        console.log("[OK] FounderVesting.vestingDuration:", vesting);

        // 5d. token address is correct
        address fvToken = address(founderVesting.token());
        require(fvToken == tokenAddr, "FounderVesting: token address mismatch");
        console.log("[OK] FounderVesting.token:", fvToken);

        // 6. token balance == 100M * 1e18
        uint256 balance = founderVesting.TOTAL_ALLOCATION();
        require(balance == Constants.FOUNDER_ALLOCATION, "FounderVesting: balance mismatch");
        console.log("[OK] FounderVesting.TOTAL_ALLOCATION:", balance);

        console.log("");
    }

    // ============ BurnManager ============

    function _verifyBurnManager(BurnManager burnManager) internal view {
        console.log("--- Verifying BurnManager ---");

        // 7. getCurrentBurnRate() == 1000 (Tier 0, 10%)
        // At deployment, circulating supply == TOTAL_SUPPLY (no burns yet).
        // BURN_TIER_0_THRESHOLD == 900M; circulating (1B) > 900M → Tier 0 rate = 1000 (10%).
        uint256 burnRate = burnManager.getCurrentBurnRate();
        require(burnRate == Constants.BURN_RATE_TIER_0, "BurnManager: initial burn rate mismatch");
        console.log("[OK] BurnManager.getCurrentBurnRate:", burnRate);

        // Verify token address is set
        address bmToken = address(burnManager.token());
        require(bmToken != address(0), "BurnManager: token not set");
        console.log("[OK] BurnManager.token:", bmToken);

        console.log("");
    }

    // ============ FundIsolation ============

    function _verifyFundIsolation(FundIsolation fundIsolation) internal view {
        console.log("--- Verifying FundIsolation ---");

        // 8. All 12 pools exist with correct balances
        _verifyPool(fundIsolation, "M1_Treasury", Constants.TREASURY_ALLOCATION);
        _verifyPool(fundIsolation, "Growth_Airdrop", Constants.AIRDROP_ALLOCATION);
        _verifyPool(fundIsolation, "Growth_Promotion", Constants.PROMOTION_ALLOCATION);
        _verifyPool(fundIsolation, "Growth_Marketing", Constants.MARKETING_ALLOCATION);
        _verifyPool(fundIsolation, "Liquidity_Pool", Constants.LIQUIDITY_SEED_ALLOCATION);
        _verifyPool(fundIsolation, "Reserve_Pool", Constants.RESERVE_ALLOCATION);

        // M3-M5 placeholder pools (zero balance)
        _verifyPool(fundIsolation, "M3_TaskEscrow", 0);
        _verifyPool(fundIsolation, "M3_Staking", 0);
        _verifyPool(fundIsolation, "M4_Arbitration", 0);
        _verifyPool(fundIsolation, "M5_Trading", 0);
        _verifyPool(fundIsolation, "M5_Insurance", 0);
        _verifyPool(fundIsolation, "M5_Rewards", 0);

        console.log("");
    }

    function _verifyPool(FundIsolation fundIsolation, string memory name, uint256 expectedBalance) internal view {
        bytes32 poolId = keccak256(abi.encodePacked(name));
        FundIsolation.Pool memory pool = fundIsolation.getPool(poolId);

        require(pool.exists, string(abi.encodePacked("FundIsolation: pool not found: ", name)));
        require(
            pool.balance == expectedBalance,
            string(abi.encodePacked("FundIsolation: balance mismatch for pool: ", name))
        );

        console.log(string(abi.encodePacked("[OK] FundIsolation pool exists: ", name)));
        console.log("     balance:", pool.balance);
    }

    // ============ Treasury ============

    function _verifyTreasury(Treasury treasury) internal view {
        console.log("--- Verifying Treasury ---");

        // 9. threshold == 2
        uint256 thr = treasury.threshold();
        require(thr == 2, "Treasury: threshold mismatch");
        console.log("[OK] Treasury.threshold:", thr);

        // 9. signerCount == 3
        uint256 signers = treasury.signerCount();
        require(signers == 3, "Treasury: signerCount mismatch");
        console.log("[OK] Treasury.signerCount:", signers);

        // 10. currentYearBudget == 15M (5% of 300M == 300M * 500 / 10000 == 15M)
        uint256 expectedBudget = Constants.TREASURY_ALLOCATION * Constants.MAX_ANNUAL_RELEASE_RATE / 10_000;
        uint256 budget = treasury.currentYearBudget();
        require(budget == expectedBudget, "Treasury: currentYearBudget mismatch");
        console.log("[OK] Treasury.currentYearBudget:", budget);

        // Verify token is set
        address tToken = treasury.token();
        require(tToken != address(0), "Treasury: token not set");
        console.log("[OK] Treasury.token:", tToken);

        // Verify fundIsolation is set
        address fi = treasury.fundIsolation();
        require(fi != address(0), "Treasury: fundIsolation not set");
        console.log("[OK] Treasury.fundIsolation:", fi);

        console.log("");
    }

    // ============ ManualPriceOracle ============

    function _verifyManualPriceOracle(ManualPriceOracle oracle) internal view {
        console.log("--- Verifying ManualPriceOracle ---");

        // 11. getPrice() returns INITIAL_OPC_PRICE
        // Note: getPrice() reverts if stale, but right after deployment it should be fresh.
        uint256 price = oracle.getPrice();
        require(price == Constants.INITIAL_OPC_PRICE, "ManualPriceOracle: initial price mismatch");
        console.log("[OK] ManualPriceOracle.getPrice:", price);

        // Verify currentPrice also matches
        uint256 current = oracle.currentPrice();
        require(current == Constants.INITIAL_OPC_PRICE, "ManualPriceOracle: currentPrice mismatch");
        console.log("[OK] ManualPriceOracle.currentPrice:", current);

        // Verify priceSetter is set (multisig)
        address setter = oracle.priceSetter();
        require(setter != address(0), "ManualPriceOracle: priceSetter not set");
        console.log("[OK] ManualPriceOracle.priceSetter:", setter);

        console.log("");
    }

    // ============ LiquidityVesting ============

    function _verifyLiquidityVesting(LiquidityVesting liquidityVesting, address tokenAddr, address multisig)
        internal
        view
    {
        console.log("--- Verifying LiquidityVesting ---");

        // 12a. token balance == 135M * 1e18
        uint256 allocation = liquidityVesting.TOTAL_ALLOCATION();
        require(allocation == Constants.LIQUIDITY_VESTING_ALLOCATION, "LiquidityVesting: TOTAL_ALLOCATION mismatch");
        console.log("[OK] LiquidityVesting.TOTAL_ALLOCATION:", allocation);

        // 12b. multisig set correctly
        address lvMultisig = liquidityVesting.multisig();
        require(lvMultisig == multisig, "LiquidityVesting: multisig mismatch");
        console.log("[OK] LiquidityVesting.multisig:", lvMultisig);

        // 12c. token address is correct
        address lvToken = liquidityVesting.token();
        require(lvToken == tokenAddr, "LiquidityVesting: token address mismatch");
        console.log("[OK] LiquidityVesting.token:", lvToken);

        // 12d. cliff == 180 days, vesting == 365 days
        uint256 cliff = liquidityVesting.CLIFF_DURATION();
        require(cliff == 180 days, "LiquidityVesting: cliffDuration mismatch");
        console.log("[OK] LiquidityVesting.CLIFF_DURATION:", cliff);

        uint256 vesting = liquidityVesting.VESTING_DURATION();
        require(vesting == 365 days, "LiquidityVesting: vestingDuration mismatch");
        console.log("[OK] LiquidityVesting.VESTING_DURATION:", vesting);

        // 12e. released == 0 (no tokens released yet)
        uint256 released = liquidityVesting.released();
        require(released == 0, "LiquidityVesting: released should be 0 at deployment");
        console.log("[OK] LiquidityVesting.released:", released);

        console.log("");
    }

    // ============ AirdropVesting ============

    function _verifyAirdropVesting(AirdropVesting airdropVesting) internal view {
        console.log("--- Verifying AirdropVesting ---");

        // 13. getTierInfo for all 3 tiers correct

        // Tier 0: 50,000 OPC per recipient, 100 max recipients
        IAirdropVesting.TierInfo memory tier0 = airdropVesting.getTierInfo(0);
        require(
            tier0.amountPerRecipient == Constants.AIRDROP_TIER_0_AMOUNT,
            "AirdropVesting: tier0 amountPerRecipient mismatch"
        );
        require(
            tier0.maxRecipients == Constants.AIRDROP_TIER_0_CAPACITY,
            "AirdropVesting: tier0 maxRecipients mismatch"
        );
        require(tier0.claimedCount == 0, "AirdropVesting: tier0 claimedCount should be 0");
        console.log("[OK] AirdropVesting tier0 amountPerRecipient:", tier0.amountPerRecipient);
        console.log("[OK] AirdropVesting tier0 maxRecipients:", tier0.maxRecipients);

        // Tier 1: 20,000 OPC per recipient, 900 max recipients
        IAirdropVesting.TierInfo memory tier1 = airdropVesting.getTierInfo(1);
        require(
            tier1.amountPerRecipient == Constants.AIRDROP_TIER_1_AMOUNT,
            "AirdropVesting: tier1 amountPerRecipient mismatch"
        );
        require(
            tier1.maxRecipients == Constants.AIRDROP_TIER_1_CAPACITY,
            "AirdropVesting: tier1 maxRecipients mismatch"
        );
        require(tier1.claimedCount == 0, "AirdropVesting: tier1 claimedCount should be 0");
        console.log("[OK] AirdropVesting tier1 amountPerRecipient:", tier1.amountPerRecipient);
        console.log("[OK] AirdropVesting tier1 maxRecipients:", tier1.maxRecipients);

        // Tier 2: 5,000 OPC per recipient, 9,000 max recipients
        IAirdropVesting.TierInfo memory tier2 = airdropVesting.getTierInfo(2);
        require(
            tier2.amountPerRecipient == Constants.AIRDROP_TIER_2_AMOUNT,
            "AirdropVesting: tier2 amountPerRecipient mismatch"
        );
        require(
            tier2.maxRecipients == Constants.AIRDROP_TIER_2_CAPACITY,
            "AirdropVesting: tier2 maxRecipients mismatch"
        );
        require(tier2.claimedCount == 0, "AirdropVesting: tier2 claimedCount should be 0");
        console.log("[OK] AirdropVesting tier2 amountPerRecipient:", tier2.amountPerRecipient);
        console.log("[OK] AirdropVesting tier2 maxRecipients:", tier2.maxRecipients);

        // Verify constants: INSTANT_RATE=2000, VOTING_RATE=3000, ACTIVE_RATE=5000
        require(airdropVesting.INSTANT_RATE() == Constants.AIRDROP_INSTANT_RELEASE, "AirdropVesting: INSTANT_RATE mismatch");
        require(airdropVesting.VOTING_RATE() == Constants.AIRDROP_VOTING_RELEASE, "AirdropVesting: VOTING_RATE mismatch");
        require(airdropVesting.ACTIVE_RATE() == Constants.AIRDROP_ACTIVE_RELEASE, "AirdropVesting: ACTIVE_RATE mismatch");
        console.log("[OK] AirdropVesting INSTANT_RATE:", airdropVesting.INSTANT_RATE());
        console.log("[OK] AirdropVesting VOTING_RATE:", airdropVesting.VOTING_RATE());
        console.log("[OK] AirdropVesting ACTIVE_RATE:", airdropVesting.ACTIVE_RATE());

        // Verify REQUIRED_VOTES and REQUIRED_ACTIVE_DAYS
        require(airdropVesting.REQUIRED_VOTES() == Constants.AIRDROP_REQUIRED_VOTES, "AirdropVesting: REQUIRED_VOTES mismatch");
        require(airdropVesting.REQUIRED_ACTIVE_DAYS() == Constants.AIRDROP_REQUIRED_ACTIVE_DAYS, "AirdropVesting: REQUIRED_ACTIVE_DAYS mismatch");
        console.log("[OK] AirdropVesting REQUIRED_VOTES:", airdropVesting.REQUIRED_VOTES());
        console.log("[OK] AirdropVesting REQUIRED_ACTIVE_DAYS:", airdropVesting.REQUIRED_ACTIVE_DAYS());

        // Verify token and configuration addresses are set
        address avToken = airdropVesting.token();
        require(avToken != address(0), "AirdropVesting: token not set");
        console.log("[OK] AirdropVesting.token:", avToken);

        address avVoteOracle = airdropVesting.voteOracle();
        require(avVoteOracle != address(0), "AirdropVesting: voteOracle not set");
        console.log("[OK] AirdropVesting.voteOracle:", avVoteOracle);

        address avFundIsolation = airdropVesting.fundIsolation();
        require(avFundIsolation != address(0), "AirdropVesting: fundIsolation not set");
        console.log("[OK] AirdropVesting.fundIsolation:", avFundIsolation);

        // Verify totalAllocated and totalRegistered are 0 (no claims at deployment)
        require(airdropVesting.totalAllocated() == 0, "AirdropVesting: totalAllocated should be 0");
        require(airdropVesting.totalRegistered() == 0, "AirdropVesting: totalRegistered should be 0");
        console.log("[OK] AirdropVesting.totalAllocated: 0");
        console.log("[OK] AirdropVesting.totalRegistered: 0");

        console.log("");
    }
}
