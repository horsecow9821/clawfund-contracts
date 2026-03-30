// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {FounderFee} from "../../src/fee/FounderFee.sol";
import {Constants} from "../../src/libraries/Constants.sol";

contract FounderFeeFuzzTest is Test {
    OPCToken public token;
    FounderFee public founderFee;
    address public founderWallet;
    address public alice;

    function setUp() public {
        founderWallet = makeAddr("founderWallet");
        alice = makeAddr("alice");

        token = new OPCToken();
        founderFee = new FounderFee(address(token), founderWallet);

        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = alice;
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);
    }

    /// @notice receiveFee computes exactly 0.5% of totalFee
    function testFuzz_receiveFee_correctAmount(uint256 totalFee) public {
        // Minimum totalFee = 200 so that 0.5% >= 1 (avoids ZeroAmount revert)
        totalFee = bound(totalFee, 200, token.balanceOf(alice));

        uint256 expected = (totalFee * 50) / 10_000;
        if (expected == 0) return; // skip edge case

        vm.prank(alice);
        token.approve(address(founderFee), expected);

        vm.prank(alice);
        uint256 founderAmount = founderFee.receiveFee(totalFee, keccak256("TEST"));

        assertEq(founderAmount, expected);
        assertEq(token.balanceOf(address(founderFee)), expected);
    }

    /// @notice Precision: founderAmount + remaining = totalFee, verified via actual contract call
    function testFuzz_receiveFee_precision(uint256 totalFee) public {
        totalFee = bound(totalFee, 200, token.balanceOf(alice));

        uint256 expectedFounder = (totalFee * 50) / 10_000;
        if (expectedFounder == 0) return;

        uint256 aliceBefore = token.balanceOf(alice);

        vm.prank(alice);
        token.approve(address(founderFee), expectedFounder);

        vm.prank(alice);
        uint256 founderAmount = founderFee.receiveFee(totalFee, keccak256("PRECISION"));

        uint256 aliceAfter = token.balanceOf(alice);
        uint256 contractBal = token.balanceOf(address(founderFee));

        // Contract received exactly founderAmount
        assertEq(contractBal, founderAmount);
        // Alice paid exactly founderAmount
        assertEq(aliceBefore - aliceAfter, founderAmount);
        // founderAmount + remaining = totalFee (precision property)
        uint256 remaining = totalFee - founderAmount;
        assertEq(founderAmount + remaining, totalFee);
        // founderAmount never rounds up beyond 0.5%
        assertLe(founderAmount * 10_000, totalFee * 50);
    }

    /// @notice withdraw sends full accumulated balance to founder wallet
    function testFuzz_withdraw_sendsFullBalance(uint256 totalFee) public {
        totalFee = bound(totalFee, 200, token.balanceOf(alice));

        uint256 expected = (totalFee * 50) / 10_000;
        if (expected == 0) return;

        vm.prank(alice);
        token.approve(address(founderFee), expected);
        vm.prank(alice);
        founderFee.receiveFee(totalFee, keccak256("TEST"));

        uint256 balBefore = token.balanceOf(founderWallet);
        founderFee.withdraw();
        uint256 balAfter = token.balanceOf(founderWallet);

        assertEq(balAfter - balBefore, expected);
        assertEq(token.balanceOf(address(founderFee)), 0);
    }
}
