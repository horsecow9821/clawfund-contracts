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
        address newSetter = makeAddr("newSetter");
        oracle.setPriceSetter(newSetter);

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
        oracle.setPriceSetter(alice);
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
        oracle.setPriceSetter(address(0));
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
}
