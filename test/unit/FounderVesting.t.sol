// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {FounderVesting} from "../../src/vesting/FounderVesting.sol";
import {IFounderVesting} from "../../src/interfaces/IFounderVesting.sol";
import {Constants} from "../../src/libraries/Constants.sol";

contract FounderVestingTest is Test {
    OPCToken public token;
    FounderVesting public vesting;
    address public beneficiary;
    address public alice;

    uint256 constant CLIFF = 180 days;
    uint256 constant VESTING = 180 days;
    uint256 constant ALLOCATION = 100_000_000 * 1e18;

    function setUp() public {
        beneficiary = makeAddr("beneficiary");
        alice = makeAddr("alice");

        token = new OPCToken();
        vesting = new FounderVesting(
            address(token),
            beneficiary,
            CLIFF,
            VESTING
        );

        // Distribute tokens: 100M to vesting, rest to alice
        address[] memory recipients = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        recipients[0] = address(vesting);
        amounts[0] = ALLOCATION;
        recipients[1] = alice;
        amounts[1] = Constants.TOTAL_SUPPLY - ALLOCATION;
        token.distributeTo(recipients, amounts);
    }

    function test_beneficiary_isCorrect() public view {
        assertEq(vesting.beneficiary(), beneficiary);
    }

    function test_token_isCorrect() public view {
        assertEq(address(vesting.token()), address(token));
    }

    function test_startTime_isDeployTime() public view {
        assertEq(vesting.startTime(), block.timestamp);
    }

    function test_cliffEnd_isCorrect() public view {
        assertEq(vesting.cliffEnd(), block.timestamp + CLIFF);
    }

    function test_vestingEnd_isCorrect() public view {
        assertEq(vesting.vestingEnd(), block.timestamp + CLIFF + VESTING);
    }

    function test_release_revertsBeforeCliff() public {
        uint256 expectedCliffEnd = vesting.cliffEnd();
        vm.warp(block.timestamp + CLIFF - 1);
        uint256 currentTime = block.timestamp;
        vm.prank(beneficiary);
        vm.expectRevert(
            abi.encodeWithSelector(IFounderVesting.CliffNotReached.selector, expectedCliffEnd, currentTime)
        );
        vesting.release();
    }

    function test_release_releasesLinearlyAfterCliff() public {
        // Warp to halfway through vesting (cliff + half vesting)
        vm.warp(block.timestamp + CLIFF + VESTING / 2);

        vm.prank(beneficiary);
        vesting.release();

        // Should have released ~50% of allocation
        uint256 expectedRelease = ALLOCATION / 2;
        assertApproxEqAbs(token.balanceOf(beneficiary), expectedRelease, 1e18);
    }

    function test_release_releasesAllAtEnd() public {
        vm.warp(block.timestamp + CLIFF + VESTING);

        vm.prank(beneficiary);
        vesting.release();

        assertEq(token.balanceOf(beneficiary), ALLOCATION);
        assertEq(vesting.released(), ALLOCATION);
    }

    function test_release_revertsIfNothingToRelease() public {
        // Release everything
        vm.warp(block.timestamp + CLIFF + VESTING);
        vm.prank(beneficiary);
        vesting.release();

        // Try to release again
        vm.prank(beneficiary);
        vm.expectRevert(IFounderVesting.NothingToRelease.selector);
        vesting.release();
    }

    function test_release_revertsIfNotBeneficiary() public {
        vm.warp(block.timestamp + CLIFF + VESTING);
        vm.prank(alice);
        vm.expectRevert(IFounderVesting.NotBeneficiary.selector);
        vesting.release();
    }

    function test_computeReleasable_duringCliff() public view {
        assertEq(vesting.computeReleasable(), 0);
    }

    function test_computeReleasable_afterFullVesting() public {
        vm.warp(block.timestamp + CLIFF + VESTING);
        assertEq(vesting.computeReleasable(), ALLOCATION);
    }

    function test_vestedPercentage_duringCliff() public view {
        assertEq(vesting.vestedPercentage(), 0);
    }

    function test_vestedPercentage_halfway() public {
        vm.warp(block.timestamp + CLIFF + VESTING / 2);
        assertApproxEqAbs(vesting.vestedPercentage(), 0.5e18, 1e15);
    }

    function test_vestedPercentage_atEnd() public {
        vm.warp(block.timestamp + CLIFF + VESTING);
        assertEq(vesting.vestedPercentage(), 1e18);
    }

    function test_multipleReleases_accumulateCorrectly() public {
        // Release at 25% through vesting
        vm.warp(block.timestamp + CLIFF + VESTING / 4);
        vm.prank(beneficiary);
        vesting.release();
        uint256 firstRelease = token.balanceOf(beneficiary);
        assertApproxEqAbs(firstRelease, ALLOCATION / 4, 1e18);

        // Release at 75% through vesting
        vm.warp(block.timestamp + VESTING / 2);
        vm.prank(beneficiary);
        vesting.release();
        uint256 totalReleased = token.balanceOf(beneficiary);
        assertApproxEqAbs(totalReleased, ALLOCATION * 3 / 4, 1e18);
    }

    function test_constructor_revertsZeroBeneficiary() public {
        vm.expectRevert(IFounderVesting.ZeroAddress.selector);
        new FounderVesting(address(token), address(0), CLIFF, VESTING);
    }

    function test_constructor_revertsZeroToken() public {
        vm.expectRevert(IFounderVesting.ZeroAddress.selector);
        new FounderVesting(address(0), beneficiary, CLIFF, VESTING);
    }

    /// @notice S2-F12: zero vestingDuration must revert to prevent div-by-zero.
    function test_constructor_revertsZeroVestingDuration() public {
        vm.expectRevert(IFounderVesting.ZeroVestingDuration.selector);
        new FounderVesting(address(token), beneficiary, CLIFF, 0);
    }

    function test_releasable_aliasForComputeReleasable() public {
        // During cliff
        assertEq(vesting.releasable(), vesting.computeReleasable());
        assertEq(vesting.releasable(), 0);

        // After cliff
        vm.warp(block.timestamp + CLIFF + VESTING / 2);
        assertEq(vesting.releasable(), vesting.computeReleasable());
        assertTrue(vesting.releasable() > 0);

        // After full vesting
        vm.warp(block.timestamp + CLIFF + VESTING);
        assertEq(vesting.releasable(), vesting.computeReleasable());
    }

    function test_TOTAL_ALLOCATION_returnsCorrectValue() public view {
        assertEq(vesting.TOTAL_ALLOCATION(), ALLOCATION);
    }

    function test_CLIFF_DURATION_returnsCorrectValue() public view {
        assertEq(vesting.CLIFF_DURATION(), CLIFF);
    }

    function test_VESTING_DURATION_returnsCorrectValue() public view {
        assertEq(vesting.VESTING_DURATION(), VESTING);
    }

    function test_release_atExactCliffBoundary() public {
        // Warp to exact cliff end
        vm.warp(vesting.cliffEnd());

        // Should be able to call release (0 elapsed in linear period = 0 releasable)
        vm.prank(beneficiary);
        vm.expectRevert(IFounderVesting.NothingToRelease.selector);
        vesting.release();
    }

    function test_release_atCliffPlusOneSecond() public {
        vm.warp(vesting.cliffEnd() + 1);

        vm.prank(beneficiary);
        vesting.release();

        // Small but nonzero amount
        assertTrue(token.balanceOf(beneficiary) > 0);
    }

    function test_vestedPercentage_afterFullVesting() public {
        vm.warp(block.timestamp + CLIFF + VESTING + 1 days);
        assertEq(vesting.vestedPercentage(), 1e18);
    }

    function test_TOTAL_ALLOCATION_afterPartialRelease() public {
        vm.warp(block.timestamp + CLIFF + VESTING / 2);
        vm.prank(beneficiary);
        vesting.release();

        // Total allocation should remain constant (balance + released)
        assertEq(vesting.TOTAL_ALLOCATION(), ALLOCATION);
    }

    /// @notice Red-team M4 / S2-F3: if external balance reduction makes
    ///         vested < released, computeReleasable returns 0 (no revert).
    function test_M4_computeReleasable_clampsToZero() public {
        // Warp to 50% vested and release
        vm.warp(block.timestamp + CLIFF + VESTING / 2);
        vm.prank(beneficiary);
        vesting.release();

        // Now burn most of the vesting contract's balance externally.
        // Use `deal` to reduce balance to simulate external drain.
        uint256 remaining = token.balanceOf(address(vesting));
        deal(address(token), address(vesting), remaining / 10, true);

        // computeReleasable must return 0 (not revert with underflow).
        assertEq(vesting.computeReleasable(), 0);
    }
}
