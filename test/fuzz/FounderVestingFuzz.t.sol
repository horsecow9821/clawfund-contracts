// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {FounderVesting} from "../../src/vesting/FounderVesting.sol";
import {Constants} from "../../src/libraries/Constants.sol";

contract FounderVestingFuzzTest is Test {
    OPCToken public token;
    FounderVesting public vesting;
    address public beneficiary;

    uint256 constant CLIFF = 365 days;
    uint256 constant VESTING = 365 days;
    uint256 constant ALLOCATION = 100_000_000 * 1e18;

    function setUp() public {
        beneficiary = makeAddr("beneficiary");

        token = new OPCToken();
        vesting = new FounderVesting(address(token), beneficiary, CLIFF, VESTING);

        // Distribute tokens: 100M to vesting, rest to beneficiary
        address[] memory recipients = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        recipients[0] = address(vesting);
        amounts[0] = ALLOCATION;
        recipients[1] = beneficiary;
        amounts[1] = Constants.TOTAL_SUPPLY - ALLOCATION;
        token.distributeTo(recipients, amounts);
    }

    /// @notice Before cliff: releasable is always 0
    function testFuzz_beforeCliff_releasableIsZero(uint256 elapsed) public {
        elapsed = bound(elapsed, 0, CLIFF - 1);
        vm.warp(block.timestamp + elapsed);
        assertEq(vesting.computeReleasable(), 0);
    }

    /// @notice During linear period: released amount is proportional and never exceeds allocation
    function testFuzz_duringVesting_releasedIsProportional(uint256 elapsed) public {
        elapsed = bound(elapsed, 0, VESTING);
        vm.warp(block.timestamp + CLIFF + elapsed);

        uint256 releasable = vesting.computeReleasable();
        uint256 expected = (ALLOCATION * elapsed) / VESTING;

        assertEq(releasable, expected);
        assertLe(releasable, ALLOCATION);
    }

    /// @notice After vesting end: releasable equals full remaining allocation
    function testFuzz_afterVestingEnd_releasableIsFull(uint256 extra) public {
        extra = bound(extra, 0, 3650 days);
        vm.warp(block.timestamp + CLIFF + VESTING + extra);

        uint256 releasable = vesting.computeReleasable();
        assertEq(releasable, ALLOCATION);
    }

    /// @notice Multiple releases at arbitrary times sum to at most the allocation
    function testFuzz_multipleReleases_neverExceedAllocation(uint256 time1, uint256 time2) public {
        // First release in the first half of vesting so there's always room for a second
        time1 = bound(time1, CLIFF + 1, CLIFF + VESTING / 2);
        time2 = bound(time2, CLIFF + VESTING / 2 + 1, CLIFF + VESTING + 365 days);

        // First release
        vm.warp(block.timestamp + time1);
        vm.prank(beneficiary);
        vesting.release();
        uint256 released1 = vesting.released();

        // Second release
        vm.warp(block.timestamp + time2 - time1);
        vm.prank(beneficiary);
        vesting.release();
        uint256 released2 = vesting.released();

        assertGe(released2, released1);
        assertLe(released2, ALLOCATION);
    }
}
