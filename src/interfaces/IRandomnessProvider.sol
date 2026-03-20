// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IRandomnessProvider - VRF Randomness Interface
/// @notice Generic randomness provider interface (Gelato VRF or alternatives)
interface IRandomnessProvider {
    // ============ Events ============
    event RandomnessRequested(uint256 indexed requestId);
    event RandomnessFulfilled(uint256 indexed requestId, uint256 randomness);

    // ============ Errors ============
    error RequestNotFound(uint256 requestId);
    error RandomnessNotReady(uint256 requestId);

    // ============ Functions ============
    function requestRandomness() external returns (uint256 requestId);
    function getRandomness(uint256 requestId) external view returns (uint256);
    function deriveMultiple(uint256 seed, uint256 count) external pure returns (uint256[] memory);
}
