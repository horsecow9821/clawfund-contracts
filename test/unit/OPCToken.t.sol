// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test, console} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {IOPCToken} from "../../src/interfaces/IOPCToken.sol";
import {Constants} from "../../src/libraries/Constants.sol";

contract OPCTokenTest is Test {
    OPCToken public token;
    address public deployer;
    address public alice;
    address public bob;
    address public burnManager;
    address public airdropVesting;

    function setUp() public {
        deployer = address(this);
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        burnManager = makeAddr("burnManager");
        airdropVesting = makeAddr("airdropVesting");
        token = new OPCToken();
    }

    // === Initialization ===

    function test_name() public view {
        assertEq(token.name(), "OpenClaw");
    }

    function test_symbol() public view {
        assertEq(token.symbol(), "OPC");
    }

    function test_decimals() public view {
        assertEq(token.decimals(), 18);
    }

    function test_initialSupplyIsZero() public view {
        assertEq(token.totalSupply(), 0);
    }

    // === Distribution ===

    function test_distributeTo_mintsCorrectAmounts() public {
        (address[] memory recipients, uint256[] memory amounts) = _buildDistribution();
        token.distributeTo(recipients, amounts);

        assertEq(token.totalSupply(), Constants.TOTAL_SUPPLY);
        assertEq(token.balanceOf(recipients[0]), amounts[0]);
        assertEq(token.balanceOf(recipients[1]), amounts[1]);
    }

    function test_distributeTo_setsMintingFinished() public {
        (address[] memory recipients, uint256[] memory amounts) = _buildDistribution();
        token.distributeTo(recipients, amounts);

        // Second call should revert
        vm.expectRevert(IOPCToken.MintingAlreadyFinished.selector);
        token.distributeTo(recipients, amounts);
    }

    function test_distributeTo_revertsTotalMismatch() public {
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = alice;
        amounts[0] = 1 ether; // Not TOTAL_SUPPLY

        vm.expectRevert(IOPCToken.TotalSupplyMismatch.selector);
        token.distributeTo(recipients, amounts);
    }

    function test_distributeTo_revertsArrayMismatch() public {
        address[] memory recipients = new address[](2);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = alice;
        recipients[1] = bob;
        amounts[0] = Constants.TOTAL_SUPPLY;

        vm.expectRevert(IOPCToken.ArrayLengthMismatch.selector);
        token.distributeTo(recipients, amounts);
    }

    function test_distributeTo_revertsZeroAddress() public {
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = address(0);
        amounts[0] = Constants.TOTAL_SUPPLY;

        vm.expectRevert(IOPCToken.InvalidRecipient.selector);
        token.distributeTo(recipients, amounts);
    }

    function test_distributeTo_revertsZeroAmount() public {
        address[] memory recipients = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        recipients[0] = alice;
        recipients[1] = bob;
        amounts[0] = 0;
        amounts[1] = Constants.TOTAL_SUPPLY;

        vm.expectRevert(IOPCToken.InvalidAmount.selector);
        token.distributeTo(recipients, amounts);
    }

    function test_distributeTo_emitsEvent() public {
        (address[] memory recipients, uint256[] memory amounts) = _buildDistribution();
        vm.expectEmit(true, true, true, true);
        emit IOPCToken.DistributionCompleted(recipients.length, Constants.TOTAL_SUPPLY);
        token.distributeTo(recipients, amounts);
    }

    function test_distributeTo_revertsNonDeployer() public {
        (address[] memory recipients, uint256[] memory amounts) = _buildDistribution();
        vm.prank(alice);
        vm.expectRevert(IOPCToken.OnlyDeployer.selector);
        token.distributeTo(recipients, amounts);
    }

    // === Burn ===

    function test_burn_sendsToDeadAddress() public {
        _distribute();
        uint256 burnAmount = 1000 * 1e18;

        vm.prank(alice);
        token.burn(burnAmount);

        assertEq(token.balanceOf(Constants.BURN_ADDRESS), burnAmount);
        assertEq(token.totalBurned(), burnAmount);
    }

    function test_burn_updatesCirculatingSupply() public {
        _distribute();
        uint256 burnAmount = 1000 * 1e18;

        vm.prank(alice);
        token.burn(burnAmount);

        assertEq(token.circulatingSupply(), Constants.TOTAL_SUPPLY - burnAmount);
    }

    function test_burn_emitsEvent() public {
        _distribute();
        uint256 burnAmount = 1000 * 1e18;

        vm.prank(alice);
        vm.expectEmit(true, true, true, true);
        emit IOPCToken.TokensBurned(alice, burnAmount);
        token.burn(burnAmount);
    }

    function test_burnFrom_onlyBurnManager() public {
        _distribute();
        token.setBurnManager(burnManager);

        vm.prank(alice);
        token.approve(burnManager, 1000 * 1e18);

        vm.prank(burnManager);
        token.burnFrom(alice, 1000 * 1e18);
        assertEq(token.totalBurned(), 1000 * 1e18);
    }

    function test_burnFrom_revertsIfNotBurnManager() public {
        _distribute();
        token.setBurnManager(burnManager);

        vm.prank(bob);
        vm.expectRevert(IOPCToken.OnlyBurnManager.selector);
        token.burnFrom(alice, 1000 * 1e18);
    }

    // === Lock / Unlock ===

    function test_lock_reducesTransferableBalance() public {
        _distribute();
        token.setAirdropVesting(airdropVesting);

        vm.prank(airdropVesting);
        token.lock(alice, 500 * 1e18, block.timestamp + 365 days);

        assertEq(token.lockedBalanceOf(alice), 500 * 1e18);

        // Transfer more than unlocked should revert
        uint256 aliceBalance = token.balanceOf(alice);
        uint256 available = aliceBalance - 500 * 1e18;

        vm.prank(alice);
        vm.expectRevert(IOPCToken.InsufficientUnlockedBalance.selector);
        token.transfer(bob, available + 1);
    }

    function test_unlock_releasesMaturedLock() public {
        _distribute();
        token.setAirdropVesting(airdropVesting);

        vm.prank(airdropVesting);
        token.lock(alice, 500 * 1e18, block.timestamp + 100);

        vm.warp(block.timestamp + 101);
        token.unlock(alice, 0);

        assertEq(token.lockedBalanceOf(alice), 0);
    }

    function test_unlock_revertsIfNotMatured() public {
        _distribute();
        token.setAirdropVesting(airdropVesting);

        vm.prank(airdropVesting);
        token.lock(alice, 500 * 1e18, block.timestamp + 100);

        vm.expectRevert(IOPCToken.LockNotMatured.selector);
        token.unlock(alice, 0);
    }

    function test_lock_revertsIfNotAirdropVesting() public {
        _distribute();
        token.setAirdropVesting(airdropVesting);

        vm.prank(bob);
        vm.expectRevert(IOPCToken.OnlyAirdropVesting.selector);
        token.lock(alice, 500 * 1e18, block.timestamp + 100);
    }

    // === Config ===

    function test_setBurnManager_onlyOnce() public {
        token.setBurnManager(burnManager);

        vm.expectRevert(IOPCToken.BurnManagerAlreadySet.selector);
        token.setBurnManager(makeAddr("other"));
    }

    function test_setAirdropVesting_onlyOnce() public {
        token.setAirdropVesting(airdropVesting);

        vm.expectRevert(IOPCToken.AirdropVestingAlreadySet.selector);
        token.setAirdropVesting(makeAddr("other"));
    }

    function test_setBurnManager_revertsZeroAddress() public {
        vm.expectRevert(IOPCToken.ZeroAddress.selector);
        token.setBurnManager(address(0));
    }

    function test_setAirdropVesting_revertsZeroAddress() public {
        vm.expectRevert(IOPCToken.ZeroAddress.selector);
        token.setAirdropVesting(address(0));
    }

    function test_setBurnManager_revertsNonDeployer() public {
        vm.prank(alice);
        vm.expectRevert(IOPCToken.OnlyDeployer.selector);
        token.setBurnManager(burnManager);
    }

    function test_setAirdropVesting_revertsNonDeployer() public {
        vm.prank(alice);
        vm.expectRevert(IOPCToken.OnlyDeployer.selector);
        token.setAirdropVesting(airdropVesting);
    }

    // === Transfer Restrictions ===

    function test_transfer_succeedsWithNoRestrictions() public {
        _distribute();
        uint256 amount = 100 * 1e18;
        uint256 bobBefore = token.balanceOf(bob);

        vm.prank(alice);
        token.transfer(bob, amount);

        assertEq(token.balanceOf(bob), bobBefore + amount);
    }

    function test_transfer_revertsToDeadAddressIfLocked() public {
        // Red-team S1-F2 fix: burning locked tokens must revert.
        // Previously the BURN_ADDRESS exemption allowed locked tokens to be
        // destroyed via burn(), leaving the victim's wallet bricked because
        // _totalLocked remained > balanceOf for the rest of the lock period.
        _distribute();
        token.setAirdropVesting(airdropVesting);

        // Lock ALL of alice's balance
        uint256 aliceBalance = token.balanceOf(alice);
        vm.prank(airdropVesting);
        token.lock(alice, aliceBalance, block.timestamp + 365 days);

        // Burning any amount must now revert because all tokens are locked.
        vm.prank(alice);
        vm.expectRevert(IOPCToken.InsufficientUnlockedBalance.selector);
        token.burn(100 * 1e18);
    }

    function test_burn_succeedsOnUnlockedPortion() public {
        // Lock only part of the balance; user can still burn the unlocked portion.
        _distribute();
        token.setAirdropVesting(airdropVesting);

        uint256 aliceBalance = token.balanceOf(alice);
        uint256 lockedAmount = aliceBalance / 2;
        vm.prank(airdropVesting);
        token.lock(alice, lockedAmount, block.timestamp + 365 days);

        uint256 burnAmount = 1000 * 1e18;
        // Precondition: burnAmount <= aliceBalance - lockedAmount
        require(burnAmount <= aliceBalance - lockedAmount, "test setup");
        vm.prank(alice);
        token.burn(burnAmount);
    }

    function test_burnFrom_revertsOnLockedTokens() public {
        // Red-team S1-F2 end-to-end: direct burnFrom must also respect the lock
        // so that the permissionless-burnFee path cannot brick a victim's wallet.
        _distribute();
        token.setAirdropVesting(airdropVesting);
        token.setBurnManager(burnManager);

        uint256 aliceBalance = token.balanceOf(alice);
        vm.prank(airdropVesting);
        token.lock(alice, aliceBalance, block.timestamp + 365 days);

        vm.prank(alice);
        token.approve(burnManager, 100 * 1e18);
        vm.prank(burnManager);
        vm.expectRevert(IOPCToken.InsufficientUnlockedBalance.selector);
        token.burnFrom(alice, 100 * 1e18);
    }

    // === View Functions ===

    function test_getLocks_returnsCorrectData() public {
        _distribute();
        token.setAirdropVesting(airdropVesting);

        uint256 unlockTime = block.timestamp + 100;
        vm.prank(airdropVesting);
        token.lock(alice, 500 * 1e18, unlockTime);

        OPCToken.LockInfo[] memory locks = token.getLocks(alice);
        assertEq(locks.length, 1);
        assertEq(locks[0].amount, 500 * 1e18);
        assertEq(locks[0].unlockTime, unlockTime);
    }

    function test_unlockedBalanceOf() public {
        _distribute();
        token.setAirdropVesting(airdropVesting);

        uint256 aliceBalance = token.balanceOf(alice);
        vm.prank(airdropVesting);
        token.lock(alice, 500 * 1e18, block.timestamp + 100);

        assertEq(token.unlockedBalanceOf(alice), aliceBalance - 500 * 1e18);
    }

    function test_lock_revertsIfUnlockTimeExpired() public {
        _distribute();
        token.setAirdropVesting(airdropVesting);

        vm.prank(airdropVesting);
        vm.expectRevert(IOPCToken.InvalidAmount.selector);
        token.lock(alice, 500 * 1e18, block.timestamp); // unlockTime == block.timestamp
    }

    function test_unlock_revertsIfIndexOutOfBounds() public {
        _distribute();
        token.setAirdropVesting(airdropVesting);

        // No locks exist for alice
        vm.expectRevert(IOPCToken.InvalidLockIndex.selector);
        token.unlock(alice, 0);
    }

    // === Helpers ===

    function _buildDistribution()
        internal
        view
        returns (address[] memory recipients, uint256[] memory amounts)
    {
        recipients = new address[](2);
        amounts = new uint256[](2);
        recipients[0] = alice;
        recipients[1] = bob;
        amounts[0] = 600_000_000 * 1e18;
        amounts[1] = 400_000_000 * 1e18;
    }

    function _distribute() internal {
        (address[] memory recipients, uint256[] memory amounts) = _buildDistribution();
        token.distributeTo(recipients, amounts);
    }

    /// @notice S1-F8 fix: direct transfer to BURN_ADDRESS must update totalBurned
    ///         and circulatingSupply, same as burn().
    function test_directTransferToBurnAddress_updatesTotalBurned() public {
        _distribute();
        uint256 amount = 500 * 1e18;
        uint256 circulatingBefore = token.circulatingSupply();
        uint256 burnedBefore = token.totalBurned();

        vm.prank(alice);
        token.transfer(Constants.BURN_ADDRESS, amount);

        assertEq(token.totalBurned(), burnedBefore + amount, "totalBurned must increase");
        assertEq(token.circulatingSupply(), circulatingBefore - amount, "circulatingSupply must decrease");
    }

    /// @notice S1-F8: burn() function still works correctly (no double-count).
    function test_burn_noDoubleCount() public {
        _distribute();
        uint256 amount = 200 * 1e18;
        uint256 burnedBefore = token.totalBurned();

        vm.prank(alice);
        token.burn(amount);

        // totalBurned should be incremented exactly once (in _update), not twice
        assertEq(token.totalBurned(), burnedBefore + amount, "burn must not double-count");
    }

    /// @notice Red-team M3 / S1-F9: if AirdropVesting is bricked (reverts on
    ///         checkTransfer), OPC transfers still work and emit an event.
    function test_M3_transfer_succeedsIfAirdropVestingBricked() public {
        _distribute();

        // Deploy a bricked AirdropVesting (always reverts on checkTransfer).
        BrickedAirdropVesting bricked = new BrickedAirdropVesting();
        token.setAirdropVesting(address(bricked));

        // Transfer should SUCCEED (fail-open) and emit AirdropVestingCallFailed.
        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit IOPCToken.AirdropVestingCallFailed(alice, 100e18);
        token.transfer(bob, 100e18);

        assertEq(token.balanceOf(bob), 400_000_000 * 1e18 + 100e18);
    }
}

/// @dev Mock AirdropVesting that always reverts on checkTransfer (M3 test)
contract BrickedAirdropVesting {
    function checkTransfer(address, uint256) external pure returns (bool) {
        revert("bricked");
    }
}
