// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ManualPriceOracle} from "../../src/oracle/ManualPriceOracle.sol";
import {IPriceOracle} from "../../src/interfaces/IPriceOracle.sol";
import {Constants} from "../../src/libraries/Constants.sol";

contract ManualPriceOracleTest is Test {
    ManualPriceOracle public oracle;
    address public owner;
    address public priceSetter;
    address public alice;

    uint256 constant INITIAL_PRICE = Constants.INITIAL_OPC_PRICE; // 1e14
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
        // price is 1e14 ($0.0001), so $1 = 1e18 / 1e14 * 1e18 = 1e22 (10000 OPC)
        assertEq(opcAmount, 10_000 * 1e18);
    }

    function test_opcToUsd_correctConversion() public view {
        uint256 opcAmount = 10_000 * 1e18; // 10000 OPC
        uint256 usdAmount = oracle.opcToUsd(opcAmount);
        // 10000 OPC * 1e14 / 1e18 = 1e18 ($1)
        assertEq(usdAmount, 1e18);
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
}
