// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ManualPriceOracle} from "../../src/oracle/ManualPriceOracle.sol";
import {Constants} from "../../src/libraries/Constants.sol";

contract ManualPriceOracleFuzzTest is Test {
    ManualPriceOracle public oracle;
    address public priceSetter;

    uint256 constant INITIAL_PRICE = Constants.INITIAL_OPC_PRICE; // 1e14
    uint256 constant MAX_STALENESS = 86_400; // 24 hours
    uint256 constant MAX_DEVIATION = Constants.MAX_PRICE_DEVIATION; // 5000 (50%)
    uint256 constant DEVIATION_DENOM = 10_000;

    function setUp() public {
        priceSetter = makeAddr("priceSetter");
        oracle = new ManualPriceOracle(priceSetter, INITIAL_PRICE, MAX_STALENESS);
    }

    /// @notice Prices within 50% deviation are accepted
    function testFuzz_setPrice_withinDeviation_succeeds(uint256 pricePct) public {
        // pricePct in [50, 150] → price in [50%, 150%] of current
        pricePct = bound(pricePct, 50, 150);
        uint256 newPrice = (INITIAL_PRICE * pricePct) / 100;
        if (newPrice == 0) newPrice = 1;

        uint256 deviation = _calcDeviation(INITIAL_PRICE, newPrice);
        if (deviation > MAX_DEVIATION) return; // skip edge cases from rounding

        vm.prank(priceSetter);
        oracle.setPrice(newPrice);

        assertEq(oracle.currentPrice(), newPrice);
    }

    /// @notice Prices exceeding 50% single deviation are rejected
    function testFuzz_setPrice_exceedingDeviation_reverts(uint256 pricePct) public {
        // pricePct in [152, 300] → always > 50% deviation
        pricePct = bound(pricePct, 152, 300);
        uint256 newPrice = (INITIAL_PRICE * pricePct) / 100;

        vm.prank(priceSetter);
        vm.expectRevert(ManualPriceOracle.ExceedsSingleDeviation.selector);
        oracle.setPrice(newPrice);
    }

    /// @notice Weekly anchor resets after ANCHOR_PERIOD, allowing larger cumulative moves
    function testFuzz_weeklyAnchor_resetsAfterPeriod(uint256 pricePct) public {
        pricePct = bound(pricePct, 80, 140);
        uint256 midPrice = (INITIAL_PRICE * pricePct) / 100;
        if (midPrice == 0) midPrice = 1;

        uint256 deviation = _calcDeviation(INITIAL_PRICE, midPrice);
        if (deviation > MAX_DEVIATION) return;

        // First update within anchor period
        vm.prank(priceSetter);
        oracle.setPrice(midPrice);

        // Warp past anchor period (7 days)
        vm.warp(block.timestamp + 7 days + 1);

        // After anchor reset, a new price within 50% of midPrice should work
        uint256 secondPrice = (midPrice * 120) / 100;
        vm.prank(priceSetter);
        oracle.setPrice(secondPrice);

        assertEq(oracle.currentPrice(), secondPrice);
        // Anchor should now be secondPrice
        assertEq(oracle.anchorPrice(), secondPrice);
    }

    /// @dev Mirrors ManualPriceOracle._calculateDeviation (red-team H7 fix:
    ///      min(old, new) as denominator for symmetric-by-ratio bounds).
    function _calcDeviation(uint256 oldP, uint256 newP) internal pure returns (uint256) {
        if (oldP == 0 || newP == 0) return type(uint256).max;
        uint256 diff = newP > oldP ? newP - oldP : oldP - newP;
        uint256 denom = newP > oldP ? oldP : newP;
        return (diff * DEVIATION_DENOM) / denom;
    }
}
