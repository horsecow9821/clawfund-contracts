// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title ILiquidityVesting - Liquidity Pool Vesting Interface
/// @notice 6-month cliff + 12-month linear vesting for liquidity allocation (135M OPC)
interface ILiquidityVesting {
    // ============ Events ============
    event TokensReleased(uint256 amount, uint256 timestamp);
    event VestingStarted(uint256 startTime, uint256 cliffEnd, uint256 vestingEnd);

    // ============ Errors ============
    error NotMultisig();
    error CliffNotReached(uint256 cliffEnd, uint256 currentTime);
    error NothingToRelease();
    error ZeroAddress();

    // ============ State Queries ============
    function TOTAL_ALLOCATION() external view returns (uint256);
    function CLIFF_DURATION() external view returns (uint256);
    function VESTING_DURATION() external view returns (uint256);
    function token() external view returns (address);
    function multisig() external view returns (address);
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
