// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {FounderFee} from "../../src/fee/FounderFee.sol";
import {IFounderFee} from "../../src/interfaces/IFounderFee.sol";
import {Constants} from "../../src/libraries/Constants.sol";

contract FounderFeeTest is Test {
    OPCToken public token;
    FounderFee public founderFee;
    address public founderWallet;
    address public alice;
    address public feeRouter;

    function setUp() public {
        founderWallet = makeAddr("founderWallet");
        alice = makeAddr("alice");
        feeRouter = makeAddr("feeRouter");

        token = new OPCToken();
        founderFee = new FounderFee(address(token), founderWallet);

        // Distribute: alice gets everything
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = alice;
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);
    }

    function test_founderHotWallet() public view {
        assertEq(founderFee.FOUNDER_HOT_WALLET(), founderWallet);
    }

    function test_feeRate() public view {
        assertEq(founderFee.FEE_RATE(), 50);
        assertEq(founderFee.FEE_DENOMINATOR(), 10_000);
    }

    function test_receiveFee_calculatesCorrectAmount() public {
        uint256 totalFee = 10_000 * 1e18; // 10,000 OPC fee
        uint256 expectedFounderAmount = totalFee * 50 / 10_000; // 50 OPC (0.5%)

        // Alice approves founderFee to pull tokens
        vm.prank(alice);
        token.approve(address(founderFee), expectedFounderAmount);

        vm.prank(alice);
        uint256 founderAmount = founderFee.receiveFee(totalFee, keccak256("M3_TASK"));

        assertEq(founderAmount, expectedFounderAmount);
        assertEq(token.balanceOf(address(founderFee)), expectedFounderAmount);
    }

    function test_receiveFee_tracksBySource() public {
        uint256 totalFee = 10_000 * 1e18;
        uint256 expectedAmount = totalFee * 50 / 10_000;

        vm.prank(alice);
        token.approve(address(founderFee), expectedAmount * 2);

        vm.prank(alice);
        founderFee.receiveFee(totalFee, keccak256("M3_TASK"));

        vm.prank(alice);
        founderFee.receiveFee(totalFee, keccak256("M5_TRADING"));

        assertEq(founderFee.feeBySource(keccak256("M3_TASK")), expectedAmount);
        assertEq(founderFee.feeBySource(keccak256("M5_TRADING")), expectedAmount);
    }

    function test_receiveFee_revertsZeroFee() public {
        vm.prank(alice);
        vm.expectRevert(IFounderFee.ZeroAmount.selector);
        founderFee.receiveFee(0, keccak256("TEST"));
    }

    function test_receiveFee_emitsEvent() public {
        uint256 totalFee = 10_000 * 1e18;
        uint256 expectedAmount = totalFee * 50 / 10_000;

        vm.prank(alice);
        token.approve(address(founderFee), expectedAmount);

        vm.prank(alice);
        vm.expectEmit(true, true, true, true);
        emit IFounderFee.FeeReceived(alice, expectedAmount, keccak256("M3_TASK"));
        founderFee.receiveFee(totalFee, keccak256("M3_TASK"));
    }

    function test_withdraw_sendsToFounderWallet() public {
        // Deposit some fees first
        uint256 totalFee = 10_000 * 1e18;
        uint256 feeAmount = totalFee * 50 / 10_000;

        vm.prank(alice);
        token.approve(address(founderFee), feeAmount);
        vm.prank(alice);
        founderFee.receiveFee(totalFee, keccak256("TEST"));

        // Withdraw
        founderFee.withdraw();

        assertEq(token.balanceOf(founderWallet), feeAmount);
        assertEq(token.balanceOf(address(founderFee)), 0);
    }

    function test_withdraw_revertsIfNoBalance() public {
        vm.expectRevert(IFounderFee.ZeroAmount.selector);
        founderFee.withdraw();
    }

    function test_withdraw_emitsEvent() public {
        uint256 totalFee = 10_000 * 1e18;
        uint256 feeAmount = totalFee * 50 / 10_000;

        vm.prank(alice);
        token.approve(address(founderFee), feeAmount);
        vm.prank(alice);
        founderFee.receiveFee(totalFee, keccak256("TEST"));

        vm.expectEmit(true, true, true, true);
        emit IFounderFee.FeeWithdrawn(founderWallet, feeAmount);
        founderFee.withdraw();
    }

    function test_pendingBalance() public {
        assertEq(founderFee.pendingBalance(), 0);

        uint256 totalFee = 10_000 * 1e18;
        uint256 feeAmount = totalFee * 50 / 10_000;

        vm.prank(alice);
        token.approve(address(founderFee), feeAmount);
        vm.prank(alice);
        founderFee.receiveFee(totalFee, keccak256("TEST"));

        assertEq(founderFee.pendingBalance(), feeAmount);
    }

    function test_totalReceived_accumulates() public {
        uint256 totalFee = 10_000 * 1e18;
        uint256 feeAmount = totalFee * 50 / 10_000;

        vm.prank(alice);
        token.approve(address(founderFee), feeAmount * 2);

        vm.prank(alice);
        founderFee.receiveFee(totalFee, keccak256("A"));
        vm.prank(alice);
        founderFee.receiveFee(totalFee, keccak256("B"));

        assertEq(founderFee.totalReceived(), feeAmount * 2);
    }

    function test_totalWithdrawn_accumulates() public {
        uint256 totalFee = 10_000 * 1e18;
        uint256 feeAmount = totalFee * 50 / 10_000;

        vm.prank(alice);
        token.approve(address(founderFee), feeAmount);
        vm.prank(alice);
        founderFee.receiveFee(totalFee, keccak256("TEST"));

        founderFee.withdraw();
        assertEq(founderFee.totalWithdrawn(), feeAmount);
    }

    function test_constructor_revertsZeroToken() public {
        vm.expectRevert(IFounderFee.ZeroAddress.selector);
        new FounderFee(address(0), founderWallet);
    }

    function test_constructor_revertsZeroWallet() public {
        vm.expectRevert(IFounderFee.ZeroAddress.selector);
        new FounderFee(address(token), address(0));
    }

    function test_receiveFee_revertsWhenFounderAmountRoundsToZero() public {
        // totalFee = 199 wei → founderAmount = 199 * 50 / 10000 = 0
        vm.prank(alice);
        vm.expectRevert(IFounderFee.ZeroAmount.selector);
        founderFee.receiveFee(199, keccak256("TEST"));
    }

    function test_feeBySource_returnsZeroForUnusedSource() public view {
        assertEq(founderFee.feeBySource(keccak256("UNUSED")), 0);
    }
}
