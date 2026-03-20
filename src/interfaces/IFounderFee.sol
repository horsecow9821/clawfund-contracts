// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IFounderFee - LLC Maintenance Fee Receiver Interface
/// @notice Receives 0.5% of all transaction fees for LLC operational costs
interface IFounderFee {
    // ============ Events ============
    event FeeReceived(address indexed from, uint256 amount, bytes32 indexed source);
    event FeeWithdrawn(address indexed to, uint256 amount);

    // ============ Errors ============
    error ZeroAmount();
    error WithdrawFailed();
    error ZeroAddress();

    // ============ State Queries ============
    function FEE_RATE() external view returns (uint256);
    function FEE_DENOMINATOR() external view returns (uint256);
    function FOUNDER_HOT_WALLET() external view returns (address);
    function token() external view returns (address);
    function totalReceived() external view returns (uint256);
    function totalWithdrawn() external view returns (uint256);
    function pendingBalance() external view returns (uint256);
    function feeBySource(bytes32 source) external view returns (uint256);

    // ============ Functions ============
    function receiveFee(uint256 totalFee, bytes32 source) external returns (uint256 founderAmount);
    function withdraw() external;
}
