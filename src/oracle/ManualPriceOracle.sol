// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";
import {Constants} from "../libraries/Constants.sol";

/// @title ManualPriceOracle - Manual OPC/USD Price Oracle
/// @notice Multisig-controlled price oracle with dual deviation guards
contract ManualPriceOracle is IPriceOracle, Ownable {
    // --- Errors ---
    error OnlyPriceSetter();
    error ExceedsSingleDeviation();
    error ExceedsWeeklyDeviation();

    // --- Events ---
    // PriceUpdated is defined in IPriceOracle

    // --- Constants ---
    uint256 public constant MAX_DEVIATION = Constants.MAX_PRICE_DEVIATION;         // 5000 (50%)
    uint256 public constant MAX_WEEKLY_DEV = Constants.MAX_WEEKLY_DEVIATION;       // 20000 (200%)
    uint256 public constant ANCHOR_PERIOD = 7 days;
    uint256 public constant DEVIATION_DENOMINATOR = 10_000;

    // --- Immutable ---
    uint256 public immutable maxStaleness;

    // --- State ---
    address public priceSetter;
    uint256 public currentPrice;
    uint256 private _lastUpdated;
    uint256 public anchorPrice;
    uint256 public anchorTimestamp;

    // ============================================================
    // Constructor
    // ============================================================

    /// @notice Deploy oracle with initial price setter and price
    /// @param _priceSetter Address authorized to update the price (should be multisig)
    /// @param _initialPrice Initial OPC/USD price (18 decimals, e.g. 1e14 = $0.0001)
    /// @param _maxStaleness Maximum allowed age of price data in seconds
    constructor(address _priceSetter, uint256 _initialPrice, uint256 _maxStaleness) Ownable(msg.sender) {
        if (_priceSetter == address(0)) revert InvalidPrice();
        if (_initialPrice == 0) revert InvalidPrice();

        priceSetter = _priceSetter;
        currentPrice = _initialPrice;
        _lastUpdated = block.timestamp;
        anchorPrice = _initialPrice;
        anchorTimestamp = block.timestamp;
        maxStaleness = _maxStaleness;
    }

    // ============================================================
    // External — price setter
    // ============================================================

    /// @notice Update OPC/USD price with dual deviation protection
    /// @param newPrice New price in 18-decimal USD representation
    function setPrice(uint256 newPrice) external {
        if (msg.sender != priceSetter) revert OnlyPriceSetter();
        if (newPrice == 0) revert InvalidPrice();

        // Single-update deviation check
        uint256 deviation = _calculateDeviation(currentPrice, newPrice);
        if (deviation > MAX_DEVIATION) revert ExceedsSingleDeviation();

        // Weekly anchor deviation check — reset anchor if period expired
        if (block.timestamp >= anchorTimestamp + ANCHOR_PERIOD) {
            anchorPrice = newPrice;
            anchorTimestamp = block.timestamp;
        } else {
            uint256 weeklyDeviation = _calculateDeviation(anchorPrice, newPrice);
            if (weeklyDeviation > MAX_WEEKLY_DEV) revert ExceedsWeeklyDeviation();
        }

        currentPrice = newPrice;
        _lastUpdated = block.timestamp;
        emit PriceUpdated(newPrice, block.timestamp);
    }

    // ============================================================
    // External — owner
    // ============================================================

    /// @notice Replace the price setter address
    /// @param newSetter New authorized price setter (should be multisig)
    function setPriceSetter(address newSetter) external onlyOwner {
        if (newSetter == address(0)) revert InvalidPrice();
        priceSetter = newSetter;
    }

    // ============================================================
    // External view — IPriceOracle
    // ============================================================

    /// @notice Get current OPC/USD price
    /// @return price Current price in 18-decimal USD representation
    function getPrice() external view override returns (uint256 price) {
        if (block.timestamp > _lastUpdated + maxStaleness) revert PriceStale();
        return currentPrice;
    }

    /// @notice Timestamp of the last price update
    /// @return timestamp Unix timestamp of last update
    function lastUpdated() external view override returns (uint256 timestamp) {
        return _lastUpdated;
    }

    /// @notice Convert USD amount to OPC tokens
    /// @param usdAmount Amount in USD (18 decimals, e.g. 1e18 = $1)
    /// @return Amount of OPC tokens (18 decimals)
    function usdToOpc(uint256 usdAmount) external view override returns (uint256) {
        return (usdAmount * 1e18) / _getValidPrice();
    }

    /// @notice Convert OPC tokens to USD amount
    /// @param opcAmount Amount of OPC tokens (18 decimals)
    /// @return Amount in USD (18 decimals, e.g. 1e18 = $1)
    function opcToUsd(uint256 opcAmount) external view override returns (uint256) {
        return (opcAmount * _getValidPrice()) / 1e18;
    }

    // ============================================================
    // Internal
    // ============================================================

    /// @dev Returns current price, reverts if stale
    function _getValidPrice() internal view returns (uint256) {
        if (block.timestamp > _lastUpdated + maxStaleness) revert PriceStale();
        return currentPrice;
    }

    /// @dev Calculate percentage deviation between two prices in basis points
    function _calculateDeviation(uint256 oldPrice, uint256 newPrice) internal pure returns (uint256) {
        if (oldPrice == 0) return type(uint256).max;
        uint256 diff = newPrice > oldPrice ? newPrice - oldPrice : oldPrice - newPrice;
        return (diff * DEVIATION_DENOMINATOR) / oldPrice;
    }
}
