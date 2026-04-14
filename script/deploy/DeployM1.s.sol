// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {OPCToken} from "../../src/token/OPCToken.sol";
import {ManualPriceOracle} from "../../src/oracle/ManualPriceOracle.sol";
import {FounderVesting} from "../../src/vesting/FounderVesting.sol";
import {FounderFee} from "../../src/fee/FounderFee.sol";
import {BurnManager} from "../../src/burn/BurnManager.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {Treasury} from "../../src/treasury/Treasury.sol";
import {AirdropVesting} from "../../src/vesting/AirdropVesting.sol";
import {LiquidityVesting} from "../../src/vesting/LiquidityVesting.sol";
import {Constants} from "../../src/libraries/Constants.sol";

/// @title DeployM1 - M1 Full Deployment Script
/// @notice Deploys all M1 contracts, configures roles, distributes 1B OPC, registers pools
contract DeployM1 is Script {
    // ============ Deployment State ============

    /// @dev M13 fix: shared deployer allocation computed once in _distribute,
    ///      reused in _registerPools to eliminate drift risk.
    uint256 private _deployerAllocation;

    OPCToken public opcToken;
    ManualPriceOracle public priceOracle;
    FounderVesting public founderVesting;
    FounderFee public founderFee;
    BurnManager public burnManager;
    FundIsolation public fundIsolation;
    Treasury public treasury;
    AirdropVesting public airdropVesting;
    LiquidityVesting public liquidityVesting;

    // ============ Run ============

    function run() external {
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);
        address founderColdWallet = vm.envAddress("FOUNDER_COLD_WALLET");
        address founderHotWallet = vm.envAddress("FOUNDER_HOT_WALLET");
        address multisig = vm.envAddress("MULTISIG_ADDRESS");

        console.log("=== DeployM1 Starting ===");
        console.log("Deployer:          ", deployer);
        console.log("Founder Cold Wallet:", founderColdWallet);
        console.log("Founder Hot Wallet: ", founderHotWallet);
        console.log("Multisig:           ", multisig);

        vm.startBroadcast(deployerKey);

        _deployContracts(deployer, founderColdWallet, founderHotWallet, multisig);
        _configure(multisig);
        _distribute(deployer);
        _registerPools(deployer, multisig);
        // C6 + C10 note: Treasury is initialized with its final 3 signers
        // directly (no deployer), so no post-deploy signer mutation is needed.
        _transferOwnerships(multisig);

        vm.stopBroadcast();

        _logSummary();

        // M13 post-run invariant: deployer must have zero OPC remaining.
        // If Constants drift causes _distribute and _registerPools to disagree,
        // the deployer would retain a non-zero balance — catch it here.
        require(
            opcToken.balanceOf(vm.addr(deployerKey)) == 0,
            "DeployM1: deployer OPC balance is non-zero after pool registration"
        );
    }

    // ============ Internal Deployment Helpers ============

    function _deployContracts(
        address deployer,
        address founderColdWallet,
        address founderHotWallet,
        address multisig
    ) internal {
        // 1. OPCToken
        opcToken = new OPCToken();
        console.log("OPCToken:           ", address(opcToken));

        // 2. ManualPriceOracle
        priceOracle = new ManualPriceOracle(multisig, Constants.INITIAL_OPC_PRICE, 86400);
        console.log("ManualPriceOracle:  ", address(priceOracle));

        // 3. FounderVesting
        founderVesting = new FounderVesting(address(opcToken), founderColdWallet, 180 days, 180 days);
        console.log("FounderVesting:     ", address(founderVesting));

        // 4. FounderFee
        founderFee = new FounderFee(address(opcToken), founderHotWallet);
        console.log("FounderFee:         ", address(founderFee));

        // 5. BurnManager (UUPS proxy)
        _deployBurnManager();

        // 6. FundIsolation (UUPS proxy)
        _deployFundIsolation(multisig);

        // 7. Treasury (UUPS proxy) — initialize directly with the final 3
        //    signers [multisig, founderColdWallet, founderHotWallet] and
        //    threshold 2. Red-team C10 (S5-F3) needed a resilient 2-of-3,
        //    and red-team C6 (S3-F4) replaced the one-step removeSigner
        //    with a 48h timelock, so the old "init with deployer + remove
        //    post-deploy" dance is no longer feasible. Going directly to
        //    the final 3 signers achieves both goals cleanly: deployer
        //    never was a signer, and any future signer-set changes require
        //    propose + 48h delay + execute.
        _deployTreasury(multisig, founderColdWallet, founderHotWallet);

        // 8. AirdropVesting (UUPS proxy)
        _deployAirdropVesting(multisig);

        // 9. LiquidityVesting
        liquidityVesting = new LiquidityVesting(address(opcToken), multisig, 90 days, 180 days);
        console.log("LiquidityVesting:   ", address(liquidityVesting));
    }

    function _deployBurnManager() internal {
        BurnManager burnImpl = new BurnManager();
        bytes memory initData = abi.encodeCall(BurnManager.initialize, (address(opcToken)));
        ERC1967Proxy proxy = new ERC1967Proxy(address(burnImpl), initData);
        burnManager = BurnManager(address(proxy));
        console.log("BurnManager (impl): ", address(burnImpl));
        console.log("BurnManager (proxy):", address(proxy));
    }

    function _deployFundIsolation(address multisig) internal {
        FundIsolation fiImpl = new FundIsolation();
        bytes memory initData = abi.encodeCall(FundIsolation.initialize, (address(opcToken), multisig, 172800));
        ERC1967Proxy proxy = new ERC1967Proxy(address(fiImpl), initData);
        fundIsolation = FundIsolation(address(proxy));
        console.log("FundIsolation (impl):", address(fiImpl));
        console.log("FundIsolation (proxy):", address(proxy));
    }

    /// @dev Red-team C6 + C10 combined fix: initialize directly with the
    ///      operational 3 signers (no deployer) and threshold 2. See
    ///      call-site comment in _deployContracts for rationale.
    function _deployTreasury(
        address multisig,
        address founderColdWallet,
        address founderHotWallet
    ) internal {
        Treasury tImpl = new Treasury();
        address[] memory signers = new address[](3);
        signers[0] = multisig;
        signers[1] = founderColdWallet;
        signers[2] = founderHotWallet;
        bytes memory initData =
            abi.encodeCall(Treasury.initialize, (address(opcToken), address(fundIsolation), signers, 2));
        ERC1967Proxy proxy = new ERC1967Proxy(address(tImpl), initData);
        treasury = Treasury(address(proxy));
        console.log("Treasury (impl):    ", address(tImpl));
        console.log("Treasury (proxy):   ", address(proxy));
    }

    function _deployAirdropVesting(address multisig) internal {
        AirdropVesting avImpl = new AirdropVesting();
        bytes memory initData = abi.encodeCall(AirdropVesting.initialize, (address(opcToken), multisig));
        ERC1967Proxy proxy = new ERC1967Proxy(address(avImpl), initData);
        airdropVesting = AirdropVesting(address(proxy));
        console.log("AirdropVesting (impl):", address(avImpl));
        console.log("AirdropVesting (proxy):", address(proxy));
    }

    // ============ Configuration ============

    function _configure(address multisig) internal {
        // 10. Configure OPCToken
        opcToken.setBurnManager(address(burnManager));
        opcToken.setAirdropVesting(address(airdropVesting));
        console.log("OPCToken: BurnManager and AirdropVesting configured");

        // 11. Configure AirdropVesting
        airdropVesting.setFundIsolation(address(fundIsolation));
        airdropVesting.initVoteOracle(multisig); // placeholder until M2 governance deployed
        console.log("AirdropVesting: FundIsolation and VoteOracle configured");
    }

    // ============ Distribution ============

    function _distribute(address deployer) internal {
        // 12. Distribute 1B OPC:
        //   FounderVesting:   100M
        //   deployer (pools): 750.5M  (300+150+50+50+0.5+200)
        //   LiquidityVesting: 149.5M
        //   Total:           1000M  ✓
        address[] memory recipients = new address[](3);
        uint256[] memory amounts = new uint256[](3);

        recipients[0] = address(founderVesting);
        amounts[0] = Constants.FOUNDER_ALLOCATION;

        recipients[1] = deployer;
        _deployerAllocation = Constants.TREASURY_ALLOCATION + Constants.AIRDROP_ALLOCATION
            + Constants.PROMOTION_ALLOCATION + Constants.MARKETING_ALLOCATION + Constants.LIQUIDITY_SEED_ALLOCATION
            + Constants.RESERVE_ALLOCATION;
        amounts[1] = _deployerAllocation;

        recipients[2] = address(liquidityVesting);
        amounts[2] = Constants.LIQUIDITY_VESTING_ALLOCATION;

        opcToken.distributeTo(recipients, amounts);
        console.log("OPCToken: 1B OPC distributed");
        console.log("  FounderVesting:    100M");
        console.log("  Deployer (pools):  750.5M");
        console.log("  LiquidityVesting:  149.5M");
    }

    // ============ Pool Registration ============

    function _registerPools(address /*deployer*/, address multisig) internal {
        // M13 fix: reuse _deployerAllocation computed in _distribute (no drift risk)
        opcToken.approve(address(fundIsolation), _deployerAllocation);

        // 13. Register active pools with balances
        // M14 fix: Growth_Promotion, Growth_Marketing, Reserve_Pool managers changed
        // from multisig to Treasury so that spending requires propose/sign/timelock.
        // Liquidity_Pool keeps multisig for fast LP seeding access.
        _registerPool("M1_Treasury", address(treasury), Constants.TREASURY_ALLOCATION);
        _registerPool("Growth_Airdrop", address(airdropVesting), Constants.AIRDROP_ALLOCATION);
        _registerPool("Growth_Promotion", address(treasury), Constants.PROMOTION_ALLOCATION);
        _registerPool("Growth_Marketing", address(treasury), Constants.MARKETING_ALLOCATION);
        _registerPool("Liquidity_Pool", multisig, Constants.LIQUIDITY_SEED_ALLOCATION);
        _registerPool("Reserve_Pool", address(treasury), Constants.RESERVE_ALLOCATION);

        // Placeholder pools for M3-M5 (zero balance)
        _registerPoolNoDeposit("M3_TaskEscrow", multisig);
        _registerPoolNoDeposit("M3_Staking", multisig);
        _registerPoolNoDeposit("M4_Arbitration", multisig);
        _registerPoolNoDeposit("M5_Trading", multisig);
        _registerPoolNoDeposit("M5_Insurance", multisig);
        _registerPoolNoDeposit("M5_Rewards", multisig);

        console.log("Placeholder pools registered: M3_TaskEscrow, M3_Staking, M4_Arbitration, M5_Trading, M5_Insurance, M5_Rewards");
    }

    function _registerPool(string memory name, address manager, uint256 amount) internal {
        bytes32 poolId = keccak256(abi.encodePacked(name));
        fundIsolation.registerPool(poolId, name, manager);
        fundIsolation.deposit(poolId, amount);
        console.log("Pool registered with deposit:", name);
    }

    function _registerPoolNoDeposit(string memory name, address manager) internal {
        bytes32 poolId = keccak256(abi.encodePacked(name));
        fundIsolation.registerPool(poolId, name, manager);
    }

    // ============ Ownership Transfers ============

    function _transferOwnerships(address multisig) internal {
        // 14-18. Transfer all contract ownerships to multisig
        fundIsolation.transferOwnership(multisig);
        console.log("FundIsolation ownership transferred to multisig");

        treasury.transferOwnership(multisig);
        console.log("Treasury ownership transferred to multisig");

        airdropVesting.transferOwnership(multisig);
        console.log("AirdropVesting ownership transferred to multisig");

        burnManager.transferOwnership(multisig);
        console.log("BurnManager ownership transferred to multisig");

        // RH4 fix: ManualPriceOracle was deployed with multisig as initial owner
        // (see constructor call above), but if deployer is the initial owner this
        // ensures ownership is properly transferred. Harmless no-op if already set.
        priceOracle.transferOwnership(multisig);
        console.log("ManualPriceOracle ownership transferred to multisig");
    }

    // ============ Summary ============

    function _logSummary() internal view {
        console.log("");
        console.log("=== DeployM1 Complete ===");
        console.log("OPCToken:           ", address(opcToken));
        console.log("ManualPriceOracle:  ", address(priceOracle));
        console.log("FounderVesting:     ", address(founderVesting));
        console.log("FounderFee:         ", address(founderFee));
        console.log("BurnManager:        ", address(burnManager));
        console.log("FundIsolation:      ", address(fundIsolation));
        console.log("Treasury:           ", address(treasury));
        console.log("AirdropVesting:     ", address(airdropVesting));
        console.log("LiquidityVesting:   ", address(liquidityVesting));
    }
}
