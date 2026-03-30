// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {LiquidityVesting} from "../../src/vesting/LiquidityVesting.sol";
import {Constants} from "../../src/libraries/Constants.sol";

contract LiquidityVestingFuzzTest is Test {
    OPCToken public token;
    LiquidityVesting public vesting;
    address public multisig;

    uint256 constant CLIFF = 180 days;
    uint256 constant VESTING = 365 days;
    uint256 constant ALLOCATION = 135_000_000 * 1e18;

    function setUp() public {
        multisig = makeAddr("multisig");

        token = new OPCToken();
        vesting = new LiquidityVesting(address(token), multisig, CLIFF, VESTING);

        address[] memory recipients = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        recipients[0] = address(vesting);
        amounts[0] = ALLOCATION;
        recipients[1] = multisig;
        amounts[1] = Constants.TOTAL_SUPPLY - ALLOCATION;
        token.distributeTo(recipients, amounts);
    }

    /// @notice Before cliff: releasable is always 0
    function testFuzz_beforeCliff_releasableIsZero(uint256 elapsed) public {
        elapsed = bound(elapsed, 0, CLIFF - 1);
        vm.warp(block.timestamp + elapsed);
        assertEq(vesting.computeReleasable(), 0);
    }

    /// @notice During linear period: released is proportional to elapsed time
    function testFuzz_duringVesting_releasedIsProportional(uint256 elapsed) public {
        elapsed = bound(elapsed, 0, VESTING);
        vm.warp(block.timestamp + CLIFF + elapsed);

        uint256 releasable = vesting.computeReleasable();
        uint256 expected = (ALLOCATION * elapsed) / VESTING;

        assertEq(releasable, expected);
        assertLe(releasable, ALLOCATION);
    }

    /// @notice After vesting end: full allocation is releasable
    function testFuzz_afterVestingEnd_releasableIsFull(uint256 extra) public {
        extra = bound(extra, 0, 3650 days);
        vm.warp(block.timestamp + CLIFF + VESTING + extra);

        uint256 releasable = vesting.computeReleasable();
        assertEq(releasable, ALLOCATION);
    }
}
