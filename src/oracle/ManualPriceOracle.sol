// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";
import {Constants} from "../libraries/Constants.sol";

/// @title ManualPriceOracle - Manual OPC/USD Price Oracle
/// @notice Multisig-controlled price oracle with dual deviation guards
/// @dev Red-team H7 / S3-F7 fix: priceSetter rotation is now 48h-timelocked
///      with event coverage, and deviation is computed symmetrically so
///      downward moves are bounded to the same 50% limit as upward moves
///      (previously oldPrice-as-denominator allowed p→p/2 to pass while
///      blocking p→2p).
contract ManualPriceOracle is IPriceOracle, Ownable {
    // --- Errors ---
    error OnlyPriceSetter();
    error ExceedsSingleDeviation();
    error ExceedsWeeklyDeviation();
    // Red-team H7: priceSetter rotation timelock
    error PriceSetterChangeNotScheduled();
    error PriceSetterChangeNotReady(uint256 readyAt, uint256 nowTs);
    error PriceSetterChangeAlreadyScheduled();

    // --- Events ---
    // PriceUpdated is defined in IPriceOracle
    // Red-team H7: priceSetter rotation lifecycle
    event PriceSetterChangeScheduled(address indexed newSetter, uint256 readyAt);
    event PriceSetterChangeCancelled(address indexed pendingSetter);
    event PriceSetterChanged(address indexed oldSetter, address indexed newSetter);

    // --- Constants ---
    uint256 public constant MAX_DEVIATION = Constants.MAX_PRICE_DEVIATION;         // 5000 (50%)
    uint256 public constant MAX_WEEKLY_DEV = Constants.MAX_WEEKLY_DEVIATION;       // 20000 (200%)
    uint256 public constant ANCHOR_PERIOD = 7 days;
    uint256 public constant DEVIATION_DENOMINATOR = 10_000;
    /// @notice 48h delay between scheduling and executing a priceSetter rotation.
    uint256 public constant PRICE_SETTER_DELAY = 48 hours;

    // --- Immutable ---
    uint256 public immutable maxStaleness;

    // --- State ---
    address public priceSetter;
    uint256 public currentPrice;
    uint256 private _lastUpdated;
    uint256 public anchorPrice;
    uint256 public anchorTimestamp;
    // Red-team H7: pending priceSetter rotation
    address public pendingPriceSetter;
    uint256 public pendingPriceSetterReadyAt;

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

    /// @notice Schedule a priceSetter rotation (48h delay + events)
    /// @dev Red-team H7 / S3-F7 fix: previously setPriceSetter was instant
    ///      and event-less, enabling silent hijack of price control. Now a
    ///      two-step schedule/execute pattern mirrors the Treasury signer
    ///      management and UUPS upgrade flows.
    /// @param newSetter New authorized price setter (should be multisig)
    function schedulePriceSetterChange(address newSetter) external onlyOwner {
        if (newSetter == address(0)) revert InvalidPrice();
        if (pendingPriceSetter != address(0)) revert PriceSetterChangeAlreadyScheduled();
        pendingPriceSetter = newSetter;
        pendingPriceSetterReadyAt = block.timestamp + PRICE_SETTER_DELAY;
        emit PriceSetterChangeScheduled(newSetter, pendingPriceSetterReadyAt);
    }

    /// @notice Execute a previously scheduled priceSetter rotation
    function executePriceSetterChange() external onlyOwner {
        address pending = pendingPriceSetter;
        if (pending == address(0)) revert PriceSetterChangeNotScheduled();
        if (block.timestamp < pendingPriceSetterReadyAt) {
            revert PriceSetterChangeNotReady(pendingPriceSetterReadyAt, block.timestamp);
        }
        address oldSetter = priceSetter;
        priceSetter = pending;
        pendingPriceSetter = address(0);
        pendingPriceSetterReadyAt = 0;
        emit PriceSetterChanged(oldSetter, pending);
    }

    /// @notice Cancel a pending priceSetter rotation
    function cancelPriceSetterChange() external onlyOwner {
        address pending = pendingPriceSetter;
        if (pending == address(0)) revert PriceSetterChangeNotScheduled();
        pendingPriceSetter = address(0);
        pendingPriceSetterReadyAt = 0;
        emit PriceSetterChangeCancelled(pending);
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

    /// @dev Calculate percentage deviation between two prices in basis points.
    /// @notice Red-team H7 / S3-F7 fix: symmetric-by-ratio denominator.
    ///      Previously `diff / oldPrice` asymmetrically bounded downward
    ///      moves at 100% regardless of magnitude — a p→p/4 crash computed
    ///      deviation = 75% which passed the 200% weekly cap, making the
    ///      cap meaningless for downward collapses.
    ///
    ///      The fix uses `min(old, new)` as the denominator, which bounds
    ///      both directions by the same *ratio*:
    ///        - upward:   (new - old) / old (unchanged: p→1.5p = 50%)
    ///        - downward: (old - new) / new (symmetric: p→0.667p = 50%)
    ///
    ///      Under the fix:
    ///        - p→p/2 = (p/2)/(p/2) = 100% → exceeds 50% single cap, REVERTS
    ///        - p→p/4 anchor drift = (3p/4)/(p/4) = 300% → exceeds 200%
    ///          weekly cap, REVERTS
    ///
    ///      Max-denominator was considered but would cap deviation at 100%
    ///      in all cases, making the 200% weekly threshold unreachable.
    function _calculateDeviation(uint256 oldPrice, uint256 newPrice) internal pure returns (uint256) {
        if (oldPrice == 0 || newPrice == 0) return type(uint256).max;
        uint256 diff = newPrice > oldPrice ? newPrice - oldPrice : oldPrice - newPrice;
        uint256 denom = newPrice > oldPrice ? oldPrice : newPrice; // min(old, new)
        return (diff * DEVIATION_DENOMINATOR) / denom;
    }
}
