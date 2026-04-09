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
        _removeDeployerFromTreasury(deployer);
        _transferOwnerships(multisig);

        vm.stopBroadcast();

        _logSummary();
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
        founderVesting = new FounderVesting(address(opcToken), founderColdWallet, 365 days, 365 days);
        console.log("FounderVesting:     ", address(founderVesting));

        // 4. FounderFee
        founderFee = new FounderFee(address(opcToken), founderHotWallet);
        console.log("FounderFee:         ", address(founderFee));

        // 5. BurnManager (UUPS proxy)
        _deployBurnManager();

        // 6. FundIsolation (UUPS proxy)
        _deployFundIsolation(multisig);

        // 7. Treasury (UUPS proxy) — 4 signers at init (deployer + 3 permanent),
        //    deployer is removed post-deployment leaving a resilient 2-of-3
        //    (multisig, founderColdWallet, founderHotWallet). See red-team S5-F3 / C10.
        _deployTreasury(deployer, multisig, founderColdWallet, founderHotWallet);

        // 8. AirdropVesting (UUPS proxy)
        _deployAirdropVesting(multisig);

        // 9. LiquidityVesting
        liquidityVesting = new LiquidityVesting(address(opcToken), multisig, 180 days, 365 days);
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

    /// @dev Red-team S5-F3 (C10) fix: initialize with 4 signers so that the
    ///      post-deploy state (after deployer removal) is 2-of-3 rather than
    ///      the previous 2-of-2 dead-man switch. Losing any single key no
    ///      longer bricks the 300M OPC Treasury.
    ///      Post-deploy set: [multisig, founderColdWallet, founderHotWallet].
    function _deployTreasury(
        address deployer,
        address multisig,
        address founderColdWallet,
        address founderHotWallet
    ) internal {
        Treasury tImpl = new Treasury();
        address[] memory signers = new address[](4);
        signers[0] = deployer;
        signers[1] = multisig;
        signers[2] = founderColdWallet;
        signers[3] = founderHotWallet;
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
        airdropVesting.setVoteOracle(multisig); // placeholder until M2 governance deployed
        console.log("AirdropVesting: FundIsolation and VoteOracle configured");
    }

    // ============ Distribution ============

    function _distribute(address deployer) internal {
        // 12. Distribute 1B OPC:
        //   FounderVesting:   100M
        //   deployer (pools): 755M  (300+150+50+50+5+200)
        //   LiquidityVesting: 145M
        //   Total:           1000M  ✓
        address[] memory recipients = new address[](3);
        uint256[] memory amounts = new uint256[](3);

        recipients[0] = address(founderVesting);
        amounts[0] = Constants.FOUNDER_ALLOCATION;

        recipients[1] = deployer;
        amounts[1] = Constants.TREASURY_ALLOCATION + Constants.AIRDROP_ALLOCATION + Constants.PROMOTION_ALLOCATION
            + Constants.MARKETING_ALLOCATION + Constants.LIQUIDITY_SEED_ALLOCATION + Constants.RESERVE_ALLOCATION;

        recipients[2] = address(liquidityVesting);
        amounts[2] = Constants.LIQUIDITY_VESTING_ALLOCATION;

        opcToken.distributeTo(recipients, amounts);
        console.log("OPCToken: 1B OPC distributed");
        console.log("  FounderVesting:    100M");
        console.log("  Deployer (pools):  755M");
        console.log("  LiquidityVesting:  145M");
    }

    // ============ Pool Registration ============

    function _registerPools(address /*deployer*/, address multisig) internal {
        // Approve FundIsolation to pull all pool deposit tokens from deployer
        uint256 totalDeposit = Constants.TREASURY_ALLOCATION + Constants.AIRDROP_ALLOCATION
            + Constants.PROMOTION_ALLOCATION + Constants.MARKETING_ALLOCATION + Constants.LIQUIDITY_SEED_ALLOCATION
            + Constants.RESERVE_ALLOCATION;
        opcToken.approve(address(fundIsolation), totalDeposit);

        // 13. Register active pools with balances
        _registerPool("M1_Treasury", address(treasury), Constants.TREASURY_ALLOCATION);
        _registerPool("Growth_Airdrop", address(airdropVesting), Constants.AIRDROP_ALLOCATION);
        _registerPool("Growth_Promotion", multisig, Constants.PROMOTION_ALLOCATION);
        _registerPool("Growth_Marketing", multisig, Constants.MARKETING_ALLOCATION);
        _registerPool("Liquidity_Pool", multisig, Constants.LIQUIDITY_SEED_ALLOCATION);
        _registerPool("Reserve_Pool", multisig, Constants.RESERVE_ALLOCATION);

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

    // ============ Treasury Signer Cleanup ============

    /// @notice Remove deployer from Treasury signers immediately after pool registration.
    /// @dev    Must run before _transferOwnerships() because removeSigner() is onlyOwner
    ///         and ownership of Treasury is still held by the deployer at this point.
    ///         Prevents the deployer EOA from remaining a permanent multisig signer
    ///         after deployment, which would otherwise be a key-leak risk.
    function _removeDeployerFromTreasury(address deployer) internal {
        treasury.removeSigner(deployer);
        console.log("Treasury: deployer removed from signers");
    }

    // ============ Ownership Transfers ============

    function _transferOwnerships(address multisig) internal {
        // 14-17. Transfer all contract ownerships to multisig
        fundIsolation.transferOwnership(multisig);
        console.log("FundIsolation ownership transferred to multisig");

        treasury.transferOwnership(multisig);
        console.log("Treasury ownership transferred to multisig");

        airdropVesting.transferOwnership(multisig);
        console.log("AirdropVesting ownership transferred to multisig");

        burnManager.transferOwnership(multisig);
        console.log("BurnManager ownership transferred to multisig");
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
