// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {LiquidityVesting} from "../../src/vesting/LiquidityVesting.sol";
import {ILiquidityVesting} from "../../src/interfaces/ILiquidityVesting.sol";
import {Constants} from "../../src/libraries/Constants.sol";

contract LiquidityVestingTest is Test {
    OPCToken public token;
    LiquidityVesting public vesting;
    address public multisig;
    address public alice;
    address public bob;

    uint256 constant CLIFF = 180 days;
    uint256 constant VESTING = 365 days;
    uint256 constant ALLOCATION = 145_000_000 * 1e18;

    function setUp() public {
        multisig = makeAddr("multisig");
        alice = makeAddr("alice");
        bob = makeAddr("bob");

        token = new OPCToken();
        vesting = new LiquidityVesting(address(token), multisig, CLIFF, VESTING);

        // Distribute tokens: 135M to vesting, rest to alice
        address[] memory recipients = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        recipients[0] = address(vesting);
        amounts[0] = ALLOCATION;
        recipients[1] = alice;
        amounts[1] = Constants.TOTAL_SUPPLY - ALLOCATION;
        token.distributeTo(recipients, amounts);
    }

    // ============ Constructor Tests ============

    /// @notice Verify all immutables are set correctly in constructor
    function test_constructor_setsImmutables() public view {
        assertEq(address(vesting.token()), address(token));
        assertEq(vesting.multisig(), multisig);
        assertEq(vesting.CLIFF_DURATION(), CLIFF);
        assertEq(vesting.VESTING_DURATION(), VESTING);
        assertEq(vesting.startTime(), block.timestamp);
        assertEq(vesting.cliffEnd(), block.timestamp + CLIFF);
        assertEq(vesting.vestingEnd(), block.timestamp + CLIFF + VESTING);
        assertEq(vesting.released(), 0);
    }

    /// @notice Constructor reverts on zero token address
    function test_constructor_revertsZeroAddress_token() public {
        vm.expectRevert(ILiquidityVesting.ZeroAddress.selector);
        new LiquidityVesting(address(0), multisig, CLIFF, VESTING);
    }

    /// @notice Constructor reverts on zero multisig address
    function test_constructor_revertsZeroAddress_multisig() public {
        vm.expectRevert(ILiquidityVesting.ZeroAddress.selector);
        new LiquidityVesting(address(token), address(0), CLIFF, VESTING);
    }

    /// @notice Zero address check covers both — combined test
    function test_constructor_revertsZeroAddress() public {
        vm.expectRevert(ILiquidityVesting.ZeroAddress.selector);
        new LiquidityVesting(address(0), address(0), CLIFF, VESTING);
    }

    /// @notice VestingStarted event is emitted in constructor
    function test_vestingStarted_eventEmitted() public {
        uint256 deployTime = block.timestamp;
        vm.expectEmit(false, false, false, true);
        emit ILiquidityVesting.VestingStarted(deployTime, deployTime + CLIFF, deployTime + CLIFF + VESTING);
        new LiquidityVesting(address(token), multisig, CLIFF, VESTING);
    }

    // ============ Release Tests ============

    /// @notice release() reverts before cliff is reached
    function test_release_revertsBeforeCliff() public {
        uint256 expectedCliffEnd = vesting.cliffEnd();
        vm.warp(block.timestamp + CLIFF - 1);
        uint256 currentTime = block.timestamp;
        vm.expectRevert(
            abi.encodeWithSelector(ILiquidityVesting.CliffNotReached.selector, expectedCliffEnd, currentTime)
        );
        vesting.release();
    }

    /// @notice release() releases linearly after cliff at midpoint
    function test_release_releasesLinearlyAfterCliff() public {
        // Warp to halfway through vesting (cliff + half vesting)
        vm.warp(block.timestamp + CLIFF + VESTING / 2);

        vesting.release();

        // Should have released ~50% of allocation
        uint256 expectedRelease = ALLOCATION / 2;
        assertApproxEqAbs(token.balanceOf(multisig), expectedRelease, 1e18);
    }

    /// @notice release() releases 100% after cliff + full vesting duration
    function test_release_releasesAllAtEnd() public {
        vm.warp(block.timestamp + CLIFF + VESTING);

        vesting.release();

        assertEq(token.balanceOf(multisig), ALLOCATION);
        assertEq(vesting.released(), ALLOCATION);
    }

    /// @notice Tokens always go to multisig, not caller
    function test_release_sendsToMultisig() public {
        vm.warp(block.timestamp + CLIFF + VESTING);

        // Called by alice (not multisig)
        vm.prank(alice);
        vesting.release();

        // Tokens should be at multisig, not alice
        assertEq(token.balanceOf(multisig), ALLOCATION);
        assertEq(token.balanceOf(alice), Constants.TOTAL_SUPPLY - ALLOCATION);
    }

    /// @notice Anyone can call release(), not just multisig
    function test_anyoneCanCallRelease() public {
        vm.warp(block.timestamp + CLIFF + VESTING);

        // Bob (random address) can call release
        vm.prank(bob);
        vesting.release(); // should not revert

        assertEq(token.balanceOf(multisig), ALLOCATION);
    }

    /// @notice release() reverts when nothing left to release (double release)
    function test_release_revertsIfNothingToRelease() public {
        vm.warp(block.timestamp + CLIFF + VESTING);

        // First release succeeds
        vesting.release();

        // Second release at same timestamp has nothing left
        vm.expectRevert(ILiquidityVesting.NothingToRelease.selector);
        vesting.release();
    }

    // ============ computeReleasable Tests ============

    /// @notice computeReleasable() returns 0 before cliff
    function test_computeReleasable_returnsZeroBeforeCliff() public view {
        assertEq(vesting.computeReleasable(), 0);
    }

    /// @notice computeReleasable() returns full allocation after vesting ends
    function test_computeReleasable_returnsAllAfterVesting() public {
        vm.warp(block.timestamp + CLIFF + VESTING);
        assertEq(vesting.computeReleasable(), ALLOCATION);
    }

    /// @notice releasable() alias matches computeReleasable()
    function test_releasable_matchesComputeReleasable() public {
        vm.warp(block.timestamp + CLIFF + VESTING / 2);
        assertEq(vesting.releasable(), vesting.computeReleasable());
    }

    // ============ vestedPercentage Tests ============

    /// @notice vestedPercentage at various timestamps
    function test_vestedPercentage_correctValues() public {
        // Before cliff: 0%
        assertEq(vesting.vestedPercentage(), 0);

        // At cliff start (exactly at cliffEnd): 0% — cliff just ended
        vm.warp(block.timestamp + CLIFF);
        assertEq(vesting.vestedPercentage(), 0);

        // Halfway through vesting: ~50%
        vm.warp(vesting.cliffEnd() + VESTING / 2);
        assertApproxEqAbs(vesting.vestedPercentage(), 0.5e18, 1e15);

        // At vestingEnd: 100%
        vm.warp(vesting.vestingEnd());
        assertEq(vesting.vestedPercentage(), 1e18);

        // After vestingEnd: still 100%
        vm.warp(vesting.vestingEnd() + 1 days);
        assertEq(vesting.vestedPercentage(), 1e18);
    }

    // ============ TOTAL_ALLOCATION Tests ============

    /// @notice TOTAL_ALLOCATION reflects balance + released
    function test_totalAllocation_isCorrect() public view {
        assertEq(vesting.TOTAL_ALLOCATION(), ALLOCATION);
    }

    /// @notice TOTAL_ALLOCATION stays consistent after partial release
    function test_totalAllocation_consistentAfterRelease() public {
        vm.warp(block.timestamp + CLIFF + VESTING / 2);
        vesting.release();

        // Should still equal initial allocation
        assertApproxEqAbs(vesting.TOTAL_ALLOCATION(), ALLOCATION, 1e18);
    }

    // ============ Interface Compliance ============

    /// @notice Contract implements ILiquidityVesting
    function test_implementsInterface() public view {
        ILiquidityVesting iface = ILiquidityVesting(address(vesting));
        assertEq(iface.multisig(), multisig);
        assertEq(address(iface.token()), address(token));
    }

    /// @notice Red-team M4 / S2-F3: if external balance reduction makes
    ///         vested < released, computeReleasable returns 0 (no revert).
    function test_M4_computeReleasable_clampsToZero() public {
        // Warp to 50% vested and release
        vm.warp(block.timestamp + CLIFF + VESTING / 2);
        vesting.release();

        // Now burn most of the vesting contract's balance externally.
        // Use `deal` to reduce balance to simulate external drain.
        uint256 remaining = token.balanceOf(address(vesting));
        deal(address(token), address(vesting), remaining / 10, true);

        // computeReleasable must return 0 (not revert with underflow).
        assertEq(vesting.computeReleasable(), 0);
    }
}
