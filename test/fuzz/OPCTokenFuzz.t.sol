// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {Constants} from "../../src/libraries/Constants.sol";

contract OPCTokenFuzzTest is Test {
    OPCToken public token;
    address public alice;
    address public bob;

    function setUp() public {
        alice = makeAddr("alice");
        bob = makeAddr("bob");

        token = new OPCToken();

        // Distribute all tokens to alice
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = alice;
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);
    }

    /// @notice Burning any valid amount never exceeds the sender's balance and
    ///         totalBurned and circulatingSupply are updated correctly.
    function testFuzz_burnNeverExceedsBalance(uint256 amount) public {
        uint256 balance = token.balanceOf(alice);
        amount = bound(amount, 1, balance);

        uint256 totalBurnedBefore = token.totalBurned();
        uint256 circulatingBefore = token.circulatingSupply();

        vm.prank(alice);
        token.burn(amount);

        assertEq(token.totalBurned(), totalBurnedBefore + amount);
        assertEq(token.circulatingSupply(), circulatingBefore - amount);
        assertEq(token.balanceOf(alice), balance - amount);
    }

    /// @notice Locking then unlocking (after warp) preserves the account balance exactly.
    function testFuzz_lockAndUnlockPreservesBalance(uint256 amount, uint256 lockDuration) public {
        uint256 balance = token.balanceOf(alice);
        amount = bound(amount, 1, balance);
        lockDuration = bound(lockDuration, 1, 365 days);

        uint256 unlockTime = block.timestamp + lockDuration;

        // The lock() function is only callable by the AirdropVesting address.
        // We set the test contract as AirdropVesting to call lock directly.
        token.setAirdropVesting(address(this));

        token.lock(alice, amount, unlockTime);

        // Balance stays the same while locked
        assertEq(token.balanceOf(alice), balance);
        assertEq(token.lockedBalanceOf(alice), amount);

        // Warp past unlock time
        vm.warp(unlockTime + 1);

        // Unlock index 0
        token.unlock(alice, 0);

        // Balance still unchanged after unlock
        assertEq(token.balanceOf(alice), balance);
        assertEq(token.lockedBalanceOf(alice), 0);
    }

    /// @notice Transferring tokens between alice and bob never changes the total supply.
    function testFuzz_transferPreservesSupply(uint256 amount) public {
        uint256 balance = token.balanceOf(alice);
        amount = bound(amount, 1, balance);

        uint256 supplyBefore = token.totalSupply();

        vm.prank(alice);
        token.transfer(bob, amount);

        assertEq(token.totalSupply(), supplyBefore);
        assertEq(token.balanceOf(alice) + token.balanceOf(bob), supplyBefore);
    }

    /// @notice After burning, circulatingSupply == TOTAL_SUPPLY - totalBurned always holds.
    function testFuzz_circulatingSupplyAlwaysConsistent(uint256 burnAmount) public {
        uint256 balance = token.balanceOf(alice);
        burnAmount = bound(burnAmount, 1, balance);

        vm.prank(alice);
        token.burn(burnAmount);

        assertEq(token.circulatingSupply(), Constants.TOTAL_SUPPLY - token.totalBurned());
    }
}
