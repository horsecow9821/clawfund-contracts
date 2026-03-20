// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IPriceOracle - Price Oracle Interface
/// @notice Generic OPC/USD price oracle interface (swappable implementations)
interface IPriceOracle {
    // ============ Events ============
    event PriceUpdated(uint256 newPrice, uint256 timestamp);

    // ============ Errors ============
    error PriceStale();
    error InvalidPrice();

    // ============ Functions ============
    function getPrice() external view returns (uint256 price);
    function lastUpdated() external view returns (uint256 timestamp);
    function usdToOpc(uint256 usdAmount) external view returns (uint256);
    function opcToUsd(uint256 opcAmount) external view returns (uint256);
}
