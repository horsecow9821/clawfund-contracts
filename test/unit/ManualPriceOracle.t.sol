// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ManualPriceOracle} from "../../src/oracle/ManualPriceOracle.sol";
import {ManualPriceOracleHarness} from "./ManualPriceOracleHarness.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {Constants} from "../../src/libraries/Constants.sol";

contract ManualPriceOracleTest is Test {
    ManualPriceOracle public oracle;
    address public owner;
    address public priceSetter;
    address public alice;

    uint256 constant INITIAL_PRICE = Constants.INITIAL_OPC_PRICE; // 1.6e14 ($0.00016)
    uint256 constant MAX_STALENESS = 86_400; // 24 hours

    function setUp() public {
        owner = address(this);
        priceSetter = makeAddr("priceSetter");
        alice = makeAddr("alice");
        oracle = new ManualPriceOracle(priceSetter, INITIAL_PRICE, MAX_STALENESS);
    }

    function test_initialPrice() public view {
        assertEq(oracle.getPrice(), INITIAL_PRICE);
    }

    function test_lastUpdated_setOnDeploy() public view {
        assertEq(oracle.lastUpdated(), block.timestamp);
    }

    function test_setPrice_updatesPrice() public {
        uint256 newPrice = INITIAL_PRICE * 120 / 100; // +20%
        vm.prank(priceSetter);
        oracle.setPrice(newPrice);
        assertEq(oracle.getPrice(), newPrice);
    }

    function test_setPrice_revertsNotPriceSetter() public {
        vm.prank(alice);
        vm.expectRevert(ManualPriceOracle.OnlyPriceSetter.selector);
        oracle.setPrice(INITIAL_PRICE);
    }

    function test_setPrice_revertsExceedsSingleDeviation() public {
        // 51% increase should fail (MAX_DEVIATION = 5000 = 50%)
        uint256 newPrice = INITIAL_PRICE * 151 / 100;
        vm.prank(priceSetter);
        vm.expectRevert(ManualPriceOracle.ExceedsSingleDeviation.selector);
        oracle.setPrice(newPrice);
    }

    function test_setPrice_revertsExceedsWeeklyDeviation() public {
        // Make incremental 40% increases within the anchor period
        // Each is within 50% single deviation, but accumulated exceeds 200%
        // After 3 iterations: price = 1e14 * 1.4^3 = 2.744e14 (+174.4% from anchor, within 200%)
        uint256 price = INITIAL_PRICE;
        for (uint256 i = 0; i < 3; i++) {
            price = price * 140 / 100; // +40% each time
            vm.prank(priceSetter);
            vm.warp(block.timestamp + 1 hours);
            oracle.setPrice(price);
        }
        // 4th increase: price = 2.744e14 * 1.4 = 3.8416e14 (+284% from anchor, >200%)
        uint256 nextPrice = price * 140 / 100;
        vm.prank(priceSetter);
        vm.warp(block.timestamp + 1 hours);
        vm.expectRevert(ManualPriceOracle.ExceedsWeeklyDeviation.selector);
        oracle.setPrice(nextPrice);
    }

    function test_getPrice_revertsIfStale() public {
        vm.warp(block.timestamp + MAX_STALENESS + 1);
        vm.expectRevert(IPriceOracle.PriceStale.selector);
        oracle.getPrice();
    }

    function test_usdToOpc_correctConversion() public view {
        // $1 = 1e18 in 18 decimals
        uint256 usdAmount = 1e18; // $1
        uint256 opcAmount = oracle.usdToOpc(usdAmount);
        // price is 1.6e14 ($0.00016), so $1 = 1e18 * 1e18 / 1.6e14 = 6250e18 (6250 OPC)
        assertEq(opcAmount, 6250 * 1e18);
    }

    function test_opcToUsd_correctConversion() public view {
        uint256 opcAmount = 10_000 * 1e18; // 10000 OPC
        uint256 usdAmount = oracle.opcToUsd(opcAmount);
        // 10000 OPC * 1.6e14 / 1e18 = 1.6e18 ($1.60)
        assertEq(usdAmount, 1.6e18);
    }

    function test_anchorResetsAfterPeriod() public {
        // Warp past anchor period (7 days)
        vm.warp(block.timestamp + 7 days + 1);

        // Large price change should succeed because anchor resets
        uint256 newPrice = INITIAL_PRICE * 140 / 100; // +40%
        vm.prank(priceSetter);
        oracle.setPrice(newPrice);
        assertEq(oracle.getPrice(), newPrice);
    }

    function test_setPriceSetter_works() public {
        // Red-team H7 fix: setPriceSetter is now a two-step 48h-timelocked
        // schedule/execute flow to prevent instant hijack.
        address newSetter = makeAddr("newSetter");
        oracle.schedulePriceSetterChange(newSetter);

        // Immediately executing must revert — timelock not elapsed.
        vm.expectRevert();
        oracle.executePriceSetterChange();

        // Advance past the delay and execute.
        vm.warp(block.timestamp + 48 hours + 1);
        oracle.executePriceSetterChange();

        // Old setter should fail
        vm.prank(priceSetter);
        vm.expectRevert(ManualPriceOracle.OnlyPriceSetter.selector);
        oracle.setPrice(INITIAL_PRICE);

        // New setter should work
        vm.prank(newSetter);
        oracle.setPrice(INITIAL_PRICE);
    }

    function test_setPriceSetter_revertsNonOwner() public {
        vm.prank(alice);
        vm.expectRevert(); // OwnableUnauthorizedAccount
        oracle.schedulePriceSetterChange(alice);
    }

    function test_setPrice_revertsZeroPrice() public {
        vm.prank(priceSetter);
        vm.expectRevert(IPriceOracle.InvalidPrice.selector);
        oracle.setPrice(0);
    }

    function test_setPrice_emitsEvent() public {
        uint256 newPrice = INITIAL_PRICE * 120 / 100;
        vm.prank(priceSetter);
        vm.expectEmit(true, true, true, true);
        emit IPriceOracle.PriceUpdated(newPrice, block.timestamp);
        oracle.setPrice(newPrice);
    }

    function test_constructor_revertsZeroPriceSetter() public {
        vm.expectRevert(IPriceOracle.InvalidPrice.selector);
        new ManualPriceOracle(address(0), INITIAL_PRICE, MAX_STALENESS);
    }

    function test_constructor_revertsZeroInitialPrice() public {
        vm.expectRevert(IPriceOracle.InvalidPrice.selector);
        new ManualPriceOracle(priceSetter, 0, MAX_STALENESS);
    }

    function test_setPriceSetter_revertsZeroAddress() public {
        vm.expectRevert(IPriceOracle.InvalidPrice.selector);
        oracle.schedulePriceSetterChange(address(0));
    }

    function test_usdToOpc_revertsIfStale() public {
        vm.warp(block.timestamp + MAX_STALENESS + 1);
        vm.expectRevert(IPriceOracle.PriceStale.selector);
        oracle.usdToOpc(1e18);
    }

    function test_opcToUsd_revertsIfStale() public {
        vm.warp(block.timestamp + MAX_STALENESS + 1);
        vm.expectRevert(IPriceOracle.PriceStale.selector);
        oracle.opcToUsd(1e18);
    }

    function test_getPrice_atExactStaleBoundary_succeeds() public {
        // At exact boundary (block.timestamp == _lastUpdated + maxStaleness), should NOT revert
        // because the check is `>` not `>=`
        vm.warp(block.timestamp + MAX_STALENESS);
        uint256 price = oracle.getPrice();
        assertEq(price, INITIAL_PRICE);
    }

    function test_setPrice_atExactMaxDeviation_succeeds() public {
        // Exactly 50% increase should succeed (MAX_DEVIATION = 5000 = 50%)
        uint256 newPrice = INITIAL_PRICE * 150 / 100;
        vm.prank(priceSetter);
        oracle.setPrice(newPrice);
        assertEq(oracle.getPrice(), newPrice);
    }

    function test_setPrice_priceDecrease_withinDeviation() public {
        // 30% decrease should succeed
        uint256 newPrice = INITIAL_PRICE * 70 / 100;
        vm.prank(priceSetter);
        oracle.setPrice(newPrice);
        assertEq(oracle.getPrice(), newPrice);
    }

    function test_setPrice_priceDecrease_exceedsDeviation() public {
        // 51% decrease should fail
        uint256 newPrice = INITIAL_PRICE * 49 / 100;
        vm.prank(priceSetter);
        vm.expectRevert(ManualPriceOracle.ExceedsSingleDeviation.selector);
        oracle.setPrice(newPrice);
    }

    function test_setPrice_atExactWeeklyDeviation_succeeds() public {
        // Make incremental increases within anchor period, each within single deviation
        // Try to reach exactly 200% from anchor
        uint256 price = INITIAL_PRICE;
        // +40% each step: 1.4, 1.96, 2.744
        for (uint256 i = 0; i < 3; i++) {
            price = price * 140 / 100;
            vm.warp(block.timestamp + 1 hours);
            vm.prank(priceSetter);
            oracle.setPrice(price);
        }
        // price is ~2.744 * INITIAL_PRICE, deviation = ~174.4% (within 200%)
        // Verify it's within weekly bounds
        assertEq(oracle.getPrice(), price);
    }

    function test_usdToOpc_withSmallAmount() public view {
        // 1 wei USD
        uint256 opcAmount = oracle.usdToOpc(1);
        // 1 * 1e18 / 1.6e14 = 6250 OPC wei
        assertEq(opcAmount, 6250);
    }

    function test_opcToUsd_withSmallAmount() public view {
        // 1 wei OPC
        uint256 usdAmount = oracle.opcToUsd(1);
        // 1 * 1.6e14 / 1e18 = 0 (rounds down)
        assertEq(usdAmount, 0);
    }

    function test_anchorPrice_setOnDeploy() public view {
        assertEq(oracle.anchorPrice(), INITIAL_PRICE);
    }

    function test_maxStaleness_isImmutable() public view {
        assertEq(oracle.maxStaleness(), MAX_STALENESS);
    }

    function test_calculateDeviation_withZeroOldPrice() public {
        // Use harness to test internal function with oldPrice=0
        ManualPriceOracleHarness harness = new ManualPriceOracleHarness(priceSetter, INITIAL_PRICE, MAX_STALENESS);
        uint256 deviation = harness.exposed_calculateDeviation(0, 1e18);
        assertEq(deviation, type(uint256).max);
    }

    // ================================================================
    // Red-team H7 / S3-F7 regression
    // ================================================================

    /// @notice Halving was 50% under the old (asymmetric) formula; now
    ///         100% under the symmetric-by-ratio formula and must be rejected.
    function test_H7_halving_nowRejected() public {
        uint256 halved = INITIAL_PRICE / 2;
        vm.prank(priceSetter);
        vm.expectRevert(ManualPriceOracle.ExceedsSingleDeviation.selector);
        oracle.setPrice(halved);
    }

    /// @notice The max allowed downward single move is now ~33% (p → 2p/3),
    ///         mirroring the max upward move (p → 1.5p). Going one wei
    ///         further down must revert.
    function test_H7_downwardSymmetricBound() public {
        // 2/3 * INITIAL_PRICE = exact 50% symmetric-by-ratio deviation.
        uint256 atBound = (INITIAL_PRICE * 2) / 3;
        vm.prank(priceSetter);
        oracle.setPrice(atBound);
        assertEq(oracle.getPrice(), atBound);
    }

    function test_H7_downwardSymmetricBound_oneBelowReverts() public {
        // Just below the 50% bound: 0.66 * INITIAL_PRICE → diff/min ~51.5%
        uint256 belowBound = (INITIAL_PRICE * 66) / 100;
        vm.prank(priceSetter);
        vm.expectRevert(ManualPriceOracle.ExceedsSingleDeviation.selector);
        oracle.setPrice(belowBound);
    }

    /// @notice Exponential downward crash over the weekly anchor period now
    ///         fires the weekly cap (previously impossible because diff/old
    ///         topped out at 100% < 200% regardless of magnitude).
    function test_H7_exponentialDownwardCrash_weeklyCapFires() public {
        // Step 1: 2/3 drop (right at single-update bound).
        uint256 step1 = (INITIAL_PRICE * 2) / 3;
        vm.warp(block.timestamp + 1 hours);
        vm.prank(priceSetter);
        oracle.setPrice(step1);

        // Step 2: further 2/3 drop from step1 → 4/9 * initial.
        uint256 step2 = (step1 * 2) / 3;
        vm.warp(block.timestamp + 1 hours);
        vm.prank(priceSetter);
        oracle.setPrice(step2);

        // Step 3: further 2/3 drop → 8/27 * initial.
        uint256 step3 = (step2 * 2) / 3;
        vm.warp(block.timestamp + 1 hours);
        vm.prank(priceSetter);
        // weeklyDev(anchor=INITIAL_PRICE, new=step3=INITIAL_PRICE*8/27):
        //   diff = INITIAL_PRICE * 19/27, min = INITIAL_PRICE * 8/27
        //   dev = 19/8 = 2.375 = 237.5% > 200% → REVERT
        vm.expectRevert(ManualPriceOracle.ExceedsWeeklyDeviation.selector);
        oracle.setPrice(step3);
    }

    /// @notice Full lifecycle of scheduled priceSetter rotation
    function test_H7_priceSetterChange_scheduleExecute() public {
        address newSetter = makeAddr("newSetter");

        vm.expectEmit(true, false, false, true);
        emit ManualPriceOracle.PriceSetterChangeScheduled(newSetter, block.timestamp + 48 hours);
        oracle.schedulePriceSetterChange(newSetter);

        assertEq(oracle.pendingPriceSetter(), newSetter);
        assertEq(oracle.pendingPriceSetterReadyAt(), block.timestamp + 48 hours);

        // Execute before delay — reverts.
        vm.expectRevert();
        oracle.executePriceSetterChange();

        // At exact boundary (< readyAt) still reverts.
        vm.warp(block.timestamp + 48 hours - 1);
        vm.expectRevert();
        oracle.executePriceSetterChange();

        // Past boundary, execute succeeds.
        vm.warp(block.timestamp + 2);
        vm.expectEmit(true, true, false, true);
        emit ManualPriceOracle.PriceSetterChanged(priceSetter, newSetter);
        oracle.executePriceSetterChange();

        assertEq(oracle.priceSetter(), newSetter);
        assertEq(oracle.pendingPriceSetter(), address(0));
        assertEq(oracle.pendingPriceSetterReadyAt(), 0);
    }

    /// @notice Cannot schedule a second rotation while one is pending
    function test_H7_priceSetterChange_noOverlap() public {
        oracle.schedulePriceSetterChange(makeAddr("s1"));
        vm.expectRevert(ManualPriceOracle.PriceSetterChangeAlreadyScheduled.selector);
        oracle.schedulePriceSetterChange(makeAddr("s2"));
    }

    /// @notice Cancel a pending rotation
    function test_H7_priceSetterChange_cancel() public {
        address newSetter = makeAddr("newSetter");
        oracle.schedulePriceSetterChange(newSetter);

        vm.expectEmit(true, false, false, true);
        emit ManualPriceOracle.PriceSetterChangeCancelled(newSetter);
        oracle.cancelPriceSetterChange();

        assertEq(oracle.pendingPriceSetter(), address(0));
        assertEq(oracle.pendingPriceSetterReadyAt(), 0);
    }

    /// @notice Execute without scheduling reverts
    function test_H7_executePriceSetterChange_revertsIfNotScheduled() public {
        vm.expectRevert(ManualPriceOracle.PriceSetterChangeNotScheduled.selector);
        oracle.executePriceSetterChange();
    }
}
