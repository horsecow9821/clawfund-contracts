// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {BurnManager} from "../../src/burn/BurnManager.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract BurnManagerFuzzTest is Test {
    OPCToken public token;
    BurnManager public burnManager;
    address public alice;

    function setUp() public {
        alice = makeAddr("alice");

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

    /// @notice After burning an arbitrary amount, getCurrentBurnRate is always within
    ///         the valid range [MIN_BURN_RATE, BURN_RATE_TIER_0].
    function testFuzz_burnRateAlwaysInValidRange(uint256 burnAmount) public {
        uint256 balance = token.balanceOf(alice);
        // Leave at least 1 token so burnFee can operate
        burnAmount = bound(burnAmount, 0, balance > 1 ? balance - 1 : 0);

        if (burnAmount > 0) {
            vm.prank(alice);
            token.burn(burnAmount);
        }

        uint256 rate = burnManager.getCurrentBurnRate();
        assertGe(rate, Constants.MIN_BURN_RATE);
        assertLe(rate, Constants.BURN_RATE_TIER_0);
    }

    /// @notice burnFee returns the correct remaining amount and the burn amount equals
    ///         feeAmount * rate / 10000.
    function testFuzz_burnFeeReturnsCorrectRemaining(uint256 feeAmount) public {
        uint256 balance = token.balanceOf(alice);
        feeAmount = bound(feeAmount, 1, balance);

        // Alice approves BurnManager to spend her tokens
        vm.prank(alice);
        token.approve(address(burnManager), feeAmount);

        uint256 rate = burnManager.getCurrentBurnRate();
        uint256 expectedBurnAmount = (feeAmount * rate) / burnManager.RATE_DENOMINATOR();
        uint256 expectedRemaining = feeAmount - expectedBurnAmount;

        // Red-team S1-F1 fix: caller must be `from` itself (or authorized feeRouter).
        vm.prank(alice);
        uint256 remaining = burnManager.burnFee(alice, feeAmount);

        assertEq(remaining, expectedRemaining);
        assertEq(burnManager.totalBurned(), expectedBurnAmount);
    }

    /// @notice burned + remaining == feeAmount (no precision loss — amounts always sum to total).
    function testFuzz_burnFeePrecision(uint256 feeAmount) public {
        uint256 balance = token.balanceOf(alice);
        feeAmount = bound(feeAmount, 1, balance);

        vm.prank(alice);
        token.approve(address(burnManager), feeAmount);

        uint256 rate = burnManager.getCurrentBurnRate();
        uint256 burnedAmount = (feeAmount * rate) / burnManager.RATE_DENOMINATOR();

        // Red-team S1-F1 fix: caller must be `from` itself (or authorized feeRouter).
        vm.prank(alice);
        uint256 remaining = burnManager.burnFee(alice, feeAmount);

        // burned + remaining must always equal feeAmount exactly
        assertEq(burnedAmount + remaining, feeAmount);
    }
}
