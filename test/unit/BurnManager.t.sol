// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {BurnManager} from "../../src/burn/BurnManager.sol";
import {IBurnManager} from "../../src/interfaces/IBurnManager.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract BurnManagerTest is Test {
    OPCToken public token;
    BurnManager public burnManager;
    address public alice;
    address public governance;

    function setUp() public {
        alice = makeAddr("alice");
        governance = makeAddr("governance");

        token = new OPCToken();

        // Deploy BurnManager via UUPS proxy
        BurnManager impl = new BurnManager();
        bytes memory initData = abi.encodeCall(BurnManager.initialize, (address(token)));
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        burnManager = BurnManager(address(proxy));

        // Set BurnManager in OPCToken
        token.setBurnManager(address(burnManager));

        // Distribute all tokens to alice
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = alice;
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);
    }

    // === Tier Rate Tests ===

    function test_getCurrentBurnRate_tier0() public view {
        // Circulating = 1B > 900M -> 10%
        assertEq(burnManager.getCurrentBurnRate(), Constants.BURN_RATE_TIER_0);
    }

    function test_getCurrentBurnRate_tier1() public {
        // Burn to get below 900M
        _burnDirectly(200_000_000 * 1e18); // circ = 800M
        assertEq(burnManager.getCurrentBurnRate(), Constants.BURN_RATE_TIER_1);
    }

    function test_getCurrentBurnRate_tier2() public {
        _burnDirectly(400_000_000 * 1e18); // circ = 600M
        assertEq(burnManager.getCurrentBurnRate(), Constants.BURN_RATE_TIER_2);
    }

    function test_getCurrentBurnRate_tier3() public {
        _burnDirectly(600_000_000 * 1e18); // circ = 400M
        assertEq(burnManager.getCurrentBurnRate(), Constants.BURN_RATE_TIER_3);
    }

    function test_getCurrentBurnRate_tier4() public {
        _burnDirectly(900_000_000 * 1e18); // circ = 100M
        assertEq(burnManager.getCurrentBurnRate(), Constants.BURN_RATE_TIER_4);
    }

    // === burnFee Tests ===

    function test_burnFee_correctBurnAndRemaining() public {
        uint256 feeAmount = 1000 * 1e18;
        // Tier 0: 10% burn rate
        uint256 expectedBurn = feeAmount * 1000 / 10_000; // 100 OPC
        uint256 expectedRemaining = feeAmount - expectedBurn; // 900 OPC

        // Alice approves BurnManager to spend from her via OPCToken
        vm.prank(alice);
        token.approve(address(burnManager), feeAmount);

        // Red-team S1-F1 fix: caller must be `from` or an authorized feeRouter.
        vm.prank(alice);
        uint256 remaining = burnManager.burnFee(alice, feeAmount);

        assertEq(remaining, expectedRemaining);
        assertEq(burnManager.totalBurned(), expectedBurn);
        assertEq(token.totalBurned(), expectedBurn);
    }

    function test_burnFee_emitsEvent() public {
        uint256 feeAmount = 1000 * 1e18;
        uint256 burnAmount = feeAmount * 1000 / 10_000;

        vm.prank(alice);
        token.approve(address(burnManager), feeAmount);

        vm.expectEmit(true, true, true, true);
        emit IBurnManager.FeeBurned(alice, feeAmount, burnAmount, 1000);
        vm.prank(alice);
        burnManager.burnFee(alice, feeAmount);
    }

    function test_burnFee_revertsZeroAmount() public {
        vm.expectRevert(IBurnManager.ZeroAmount.selector);
        vm.prank(alice);
        burnManager.burnFee(alice, 0);
    }

    // --- Red-team S1-F1 regression tests ---

    function test_burnFee_revertsIfCallerNotFromOrRouter() public {
        // Alice approves BurnManager, then a third party tries to trigger her burn.
        uint256 feeAmount = 1000 * 1e18;
        vm.prank(alice);
        token.approve(address(burnManager), feeAmount);

        address attacker = makeAddr("attacker");
        vm.prank(attacker);
        vm.expectRevert(IBurnManager.NotAuthorized.selector);
        burnManager.burnFee(alice, feeAmount);
    }

    function test_burnFee_succeedsFromSelfCall() public {
        // Alice self-burn path (fee payer invokes burnFee on herself).
        uint256 feeAmount = 500 * 1e18;
        vm.prank(alice);
        token.approve(address(burnManager), feeAmount);

        vm.prank(alice);
        uint256 remaining = burnManager.burnFee(alice, feeAmount);
        assertEq(remaining, feeAmount - (feeAmount * 1000 / 10_000));
    }

    function test_burnFee_succeedsFromFeeRouter() public {
        // Owner designates a fee-router; the router may burn on behalf of others.
        address router = makeAddr("router");
        burnManager.setFeeRouter(router);
        assertEq(burnManager.feeRouter(), router);

        uint256 feeAmount = 2000 * 1e18;
        vm.prank(alice);
        token.approve(address(burnManager), feeAmount);

        vm.prank(router);
        uint256 remaining = burnManager.burnFee(alice, feeAmount);
        assertEq(remaining, feeAmount - (feeAmount * 1000 / 10_000));
    }

    function test_setFeeRouter_onlyOwner() public {
        address router = makeAddr("router");
        vm.prank(alice);
        vm.expectRevert();
        burnManager.setFeeRouter(router);
    }

    function test_setFeeRouter_oneTime() public {
        address router1 = makeAddr("router1");
        address router2 = makeAddr("router2");
        burnManager.setFeeRouter(router1);
        vm.expectRevert(IBurnManager.FeeRouterAlreadySet.selector);
        burnManager.setFeeRouter(router2);
    }

    function test_setFeeRouter_rejectsZero() public {
        vm.expectRevert(IBurnManager.ZeroAddress.selector);
        burnManager.setFeeRouter(address(0));
    }

    // === Governance Tests ===

    function test_setGovernance_works() public {
        burnManager.setGovernance(governance);
        assertEq(burnManager.governance(), governance);
    }

    function test_setGovernance_revertsNonOwner() public {
        vm.prank(alice);
        vm.expectRevert();
        burnManager.setGovernance(governance);
    }

    function test_setGovernance_revertsZeroAddress() public {
        vm.expectRevert(IBurnManager.ZeroAddress.selector);
        burnManager.setGovernance(address(0));
    }

    /// @notice Red-team M1 / S1-F5: setGovernance is one-time.
    function test_M1_setGovernance_revertsIfAlreadySet() public {
        burnManager.setGovernance(governance);
        vm.expectRevert(IBurnManager.GovernanceAlreadySet.selector);
        burnManager.setGovernance(makeAddr("other"));
    }

    function test_updateThresholds_onlyGovernance() public {
        burnManager.setGovernance(governance);
        uint256[5] memory thresholds = [uint256(900e24), 700e24, 500e24, 200e24, 0];
        uint256[5] memory rates = [uint256(800), 400, 150, 80, 10];

        vm.prank(alice);
        vm.expectRevert(IBurnManager.NotGovernance.selector);
        burnManager.updateThresholds(thresholds, rates);

        vm.prank(governance);
        burnManager.updateThresholds(thresholds, rates);
    }

    function test_updateThresholds_rejectsRateBelowMinimum() public {
        burnManager.setGovernance(governance);
        uint256[5] memory thresholds = [uint256(900e24), 700e24, 500e24, 200e24, 0];
        uint256[5] memory rates = [uint256(800), 400, 150, 80, 5]; // 5 < MIN_BURN_RATE(10)

        vm.prank(governance);
        vm.expectRevert(IBurnManager.InvalidRates.selector);
        burnManager.updateThresholds(thresholds, rates);
    }

    /// @notice Red-team M2 / S1-F6: rate > RATE_DENOMINATOR causes underflow DoS.
    function test_M2_updateThresholds_rejectsRateAboveDenominator() public {
        burnManager.setGovernance(governance);
        uint256[5] memory thresholds = [uint256(900e24), 700e24, 500e24, 200e24, 0];
        // rate[0] = 20000 (200%) → burnAmount > feeAmount → underflow
        uint256[5] memory rates = [uint256(20000), 400, 150, 80, 10];

        vm.prank(governance);
        vm.expectRevert(IBurnManager.InvalidRates.selector);
        burnManager.updateThresholds(thresholds, rates);
    }

    /// @notice Red-team M2 / S1-F6: rate exactly at RATE_DENOMINATOR (100%) is allowed.
    function test_M2_updateThresholds_rateAtDenominatorAllowed() public {
        burnManager.setGovernance(governance);
        uint256[5] memory thresholds = [uint256(900e24), 700e24, 500e24, 200e24, 0];
        uint256[5] memory rates = [uint256(10000), 5000, 2500, 1000, 500]; // 100% max

        vm.prank(governance);
        burnManager.updateThresholds(thresholds, rates);
    }

    // === UUPS Tests ===

    function test_initialize_revertsOnDoubleInit() public {
        vm.expectRevert();
        burnManager.initialize(address(token));
    }

    function test_getTiers_returnsCorrectDefaults() public view {
        IBurnManager.BurnTier[5] memory tiers = burnManager.getTiers();
        assertEq(tiers[0].threshold, Constants.BURN_TIER_0_THRESHOLD);
        assertEq(tiers[0].rate, Constants.BURN_RATE_TIER_0);
        assertEq(tiers[4].threshold, 0);
        assertEq(tiers[4].rate, Constants.BURN_RATE_TIER_4);
    }

    function test_burnFee_withSmallFee_zeroBurn() public {
        // At tier 4 (0.1% = rate 10), fee of 99 wei → burn = 99 * 10 / 10000 = 0
        _burnDirectly(900_000_000 * 1e18); // get to tier 4

        uint256 feeAmount = 99; // 99 wei
        vm.prank(alice);
        token.approve(address(burnManager), feeAmount);

        vm.prank(alice);
        uint256 remaining = burnManager.burnFee(alice, feeAmount);

        // burnAmount = 0, so remaining = feeAmount
        assertEq(remaining, feeAmount);
        // No burn happened at BurnManager level
    }

    function test_updateThresholds_revertsNonDecreasingThresholds() public {
        burnManager.setGovernance(governance);
        // thresholds[0] == thresholds[1], should revert
        uint256[5] memory thresholds = [uint256(900e24), 900e24, 500e24, 200e24, 0];
        uint256[5] memory rates = [uint256(1000), 500, 200, 100, 10];

        vm.prank(governance);
        vm.expectRevert(IBurnManager.InvalidThresholds.selector);
        burnManager.updateThresholds(thresholds, rates);
    }

    function test_updateThresholds_revertsIncreasingThresholds() public {
        burnManager.setGovernance(governance);
        // thresholds[1] > thresholds[0], should revert
        uint256[5] memory thresholds = [uint256(700e24), 900e24, 500e24, 200e24, 0];
        uint256[5] memory rates = [uint256(1000), 500, 200, 100, 10];

        vm.prank(governance);
        vm.expectRevert(IBurnManager.InvalidThresholds.selector);
        burnManager.updateThresholds(thresholds, rates);
    }

    function test_getCurrentBurnRate_atExactThreshold() public {
        // Burn so circulating supply = exactly 900M (tier 0 threshold)
        _burnDirectly(100_000_000 * 1e18); // circ = 900M exactly
        // circulating == threshold, so circulating > threshold is FALSE
        // Should fall through to tier 1
        assertEq(burnManager.getCurrentBurnRate(), Constants.BURN_RATE_TIER_1);
    }

    function test_burnFee_emitsEventWithZeroBurn() public {
        _burnDirectly(900_000_000 * 1e18); // get to tier 4

        uint256 feeAmount = 99; // will result in 0 burn
        vm.prank(alice);
        token.approve(address(burnManager), feeAmount);

        vm.expectEmit(true, true, true, true);
        emit IBurnManager.FeeBurned(alice, feeAmount, 0, Constants.BURN_RATE_TIER_4);
        vm.prank(alice);
        burnManager.burnFee(alice, feeAmount);
    }

    function test_updateThresholds_updatesAndEmits() public {
        burnManager.setGovernance(governance);
        uint256[5] memory thresholds = [uint256(800e24), 600e24, 400e24, 100e24, 0];
        uint256[5] memory rates = [uint256(800), 400, 150, 80, 10];

        vm.prank(governance);
        vm.expectEmit(true, true, true, true);
        emit IBurnManager.ThresholdsUpdated(thresholds, rates, governance);
        burnManager.updateThresholds(thresholds, rates);

        // Verify tiers updated
        IBurnManager.BurnTier[5] memory tiers = burnManager.getTiers();
        assertEq(tiers[0].threshold, 800e24);
        assertEq(tiers[0].rate, 800);
        assertEq(tiers[4].rate, 10);
    }

    function test_initialize_revertsZeroToken() public {
        BurnManager impl = new BurnManager();
        vm.expectRevert(IBurnManager.ZeroAddress.selector);
        new ERC1967Proxy(address(impl), abi.encodeCall(BurnManager.initialize, (address(0))));
    }

    function test_upgradeToAndCall_onlyOwner() public {
        BurnManager newImpl = new BurnManager();
        // Owner must schedule first, wait 72h, then execute.
        burnManager.scheduleUpgrade(address(newImpl));
        vm.warp(block.timestamp + 72 hours + 1);
        burnManager.upgradeToAndCall(address(newImpl), "");

        // Non-owner cannot schedule even the next upgrade
        BurnManager anotherImpl = new BurnManager();
        vm.prank(alice);
        vm.expectRevert();
        burnManager.scheduleUpgrade(address(anotherImpl));

        // And non-owner cannot call upgradeToAndCall directly either
        vm.prank(alice);
        vm.expectRevert();
        burnManager.upgradeToAndCall(address(anotherImpl), "");
    }

    // --- Red-team C2/C5 regression tests ---

    function test_upgrade_revertsIfNotScheduled() public {
        BurnManager newImpl = new BurnManager();
        vm.expectRevert(IBurnManager.UpgradeNotScheduled.selector);
        burnManager.upgradeToAndCall(address(newImpl), "");
    }

    function test_upgrade_revertsIfBeforeDelay() public {
        BurnManager newImpl = new BurnManager();
        burnManager.scheduleUpgrade(address(newImpl));
        // No warp -> must revert
        vm.expectRevert();
        burnManager.upgradeToAndCall(address(newImpl), "");
    }

    function test_upgrade_revertsIfWrongImpl() public {
        BurnManager newImpl = new BurnManager();
        BurnManager otherImpl = new BurnManager();
        burnManager.scheduleUpgrade(address(newImpl));
        vm.warp(block.timestamp + 72 hours + 1);
        vm.expectRevert();
        burnManager.upgradeToAndCall(address(otherImpl), "");
    }

    function test_cancelUpgrade_clearsSchedule() public {
        BurnManager newImpl = new BurnManager();
        burnManager.scheduleUpgrade(address(newImpl));
        burnManager.cancelUpgrade();
        vm.warp(block.timestamp + 72 hours + 1);
        vm.expectRevert(IBurnManager.UpgradeNotScheduled.selector);
        burnManager.upgradeToAndCall(address(newImpl), "");
    }

    function test_scheduleUpgrade_onlyOwner() public {
        BurnManager newImpl = new BurnManager();
        vm.prank(alice);
        vm.expectRevert();
        burnManager.scheduleUpgrade(address(newImpl));
    }

    /// @notice R2-S4-F2: scheduleUpgrade must revert if an upgrade is already pending.
    function test_scheduleUpgrade_revertsIfAlreadyScheduled() public {
        BurnManager newImpl1 = new BurnManager();
        BurnManager newImpl2 = new BurnManager();
        burnManager.scheduleUpgrade(address(newImpl1));
        vm.expectRevert(IBurnManager.UpgradeAlreadyScheduled.selector);
        burnManager.scheduleUpgrade(address(newImpl2));
    }

    /// @notice R2-S4-F2: after cancel, a new schedule should succeed.
    function test_scheduleUpgrade_succeedsAfterCancel() public {
        BurnManager newImpl1 = new BurnManager();
        BurnManager newImpl2 = new BurnManager();
        burnManager.scheduleUpgrade(address(newImpl1));
        burnManager.cancelUpgrade();
        burnManager.scheduleUpgrade(address(newImpl2)); // should NOT revert
        assertEq(burnManager.pendingUpgradeImpl(), address(newImpl2));
    }

    // --- RH1: UUPS upgrade execution window tests ---

    /// @notice RH1: schedule upgrade, warp past readyAt + UPGRADE_EXECUTION_WINDOW → revert UpgradeExpired
    function test_RH1_upgradeExpired_reverts() public {
        BurnManager newImpl = new BurnManager();
        burnManager.scheduleUpgrade(address(newImpl));
        // Warp past the full execution window: UPGRADE_DELAY + UPGRADE_EXECUTION_WINDOW + 1
        vm.warp(block.timestamp + burnManager.UPGRADE_DELAY() + burnManager.UPGRADE_EXECUTION_WINDOW() + 1);
        vm.expectRevert(IBurnManager.UpgradeExpired.selector);
        burnManager.upgradeToAndCall(address(newImpl), "");
    }

    /// @notice RH1: schedule upgrade, warp to readyAt + 1 → upgrade succeeds
    function test_RH1_upgradeWithinWindow_succeeds() public {
        BurnManager newImpl = new BurnManager();
        burnManager.scheduleUpgrade(address(newImpl));
        // Warp to exactly readyAt + 1 (within execution window)
        vm.warp(block.timestamp + burnManager.UPGRADE_DELAY() + 1);
        burnManager.upgradeToAndCall(address(newImpl), "");
    }

    /// @notice RH1: schedule upgrade, warp to readyAt + UPGRADE_EXECUTION_WINDOW + 1 → revert UpgradeExpired
    function test_RH1_upgradeAfterWindow_reverts() public {
        BurnManager newImpl = new BurnManager();
        burnManager.scheduleUpgrade(address(newImpl));
        // Warp to exactly one second past the execution window end
        vm.warp(block.timestamp + burnManager.UPGRADE_DELAY() + burnManager.UPGRADE_EXECUTION_WINDOW() + 1);
        vm.expectRevert(IBurnManager.UpgradeExpired.selector);
        burnManager.upgradeToAndCall(address(newImpl), "");
    }

    // === Helpers ===

    function _burnDirectly(uint256 amount) internal {
        vm.prank(alice);
        token.burn(amount);
    }
}
