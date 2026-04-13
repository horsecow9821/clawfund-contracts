// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title IFounderVesting - Founder Token Vesting Interface
/// @notice 1-year cliff + 12-month linear vesting for founder allocation (100M OPC)
interface IFounderVesting {
    // ============ Events ============
    event TokensReleased(address indexed beneficiary, uint256 amount);
    event VestingStarted(uint256 startTime, uint256 cliffEnd, uint256 vestingEnd);

    // ============ Errors ============
    error NotBeneficiary();
    error CliffNotReached(uint256 cliffEnd, uint256 currentTime);
    error NothingToRelease();
    error ZeroAddress();
    error ZeroVestingDuration();

    // ============ State Queries ============
    function TOTAL_ALLOCATION() external view returns (uint256);
    function CLIFF_DURATION() external view returns (uint256);
    function VESTING_DURATION() external view returns (uint256);
    function token() external view returns (IERC20);
    function beneficiary() external view returns (address);
    function startTime() external view returns (uint256);
    function cliffEnd() external view returns (uint256);
    function vestingEnd() external view returns (uint256);
    function released() external view returns (uint256);
    function releasable() external view returns (uint256);

    // ============ Functions ============
    function computeReleasable() external view returns (uint256);
    function release() external;
    function vestedPercentage() external view returns (uint256);
}
