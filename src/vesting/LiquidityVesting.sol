// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ILiquidityVesting} from "../interfaces/ILiquidityVesting.sol";

/// @title LiquidityVesting - Liquidity Pool Token Vesting
/// @notice 6-month cliff + 12-month linear vesting for liquidity allocation (145M OPC).
/// @notice Immutable contract — no proxy. Anyone can call release(); tokens always go to multisig.
contract LiquidityVesting is ILiquidityVesting {
    using SafeERC20 for IERC20;

    // --- Immutables ---
    /// @inheritdoc ILiquidityVesting
    address public immutable token;
    /// @inheritdoc ILiquidityVesting
    address public immutable multisig;
    /// @inheritdoc ILiquidityVesting
    uint256 public immutable startTime;
    /// @inheritdoc ILiquidityVesting
    uint256 public immutable cliffEnd;
    /// @inheritdoc ILiquidityVesting
    uint256 public immutable vestingEnd;

    // --- Private immutables (exposed via CLIFF_DURATION / VESTING_DURATION) ---
    uint256 private immutable _cliffDuration;
    uint256 private immutable _vestingDuration;

    // --- State ---
    /// @inheritdoc ILiquidityVesting
    uint256 public released;

    /// @notice Deploy the liquidity vesting contract
    /// @param _token Address of the OPC token contract
    /// @param _multisig Address of the multisig that receives released tokens
    /// @param cliffDuration_ Cliff period in seconds (typically 180 days)
    /// @param vestingDuration_ Linear vesting duration in seconds after cliff (typically 365 days)
    constructor(address _token, address _multisig, uint256 cliffDuration_, uint256 vestingDuration_) {
        if (_token == address(0)) revert ZeroAddress();
        if (_multisig == address(0)) revert ZeroAddress();

        token = _token;
        multisig = _multisig;
        _cliffDuration = cliffDuration_;
        _vestingDuration = vestingDuration_;
        startTime = block.timestamp;
        cliffEnd = block.timestamp + cliffDuration_;
        vestingEnd = block.timestamp + cliffDuration_ + vestingDuration_;

        emit VestingStarted(startTime, cliffEnd, vestingEnd);
    }

    /// @notice Release vested tokens to the multisig address
    /// @notice Anyone can call this function — tokens always go to multisig
    function release() external {
        if (block.timestamp < cliffEnd) revert CliffNotReached(cliffEnd, block.timestamp);

        uint256 amount = computeReleasable();
        if (amount == 0) revert NothingToRelease();

        released += amount;
        IERC20(token).safeTransfer(multisig, amount);
        emit TokensReleased(amount, block.timestamp);
    }

    /// @notice Compute the currently releasable amount of tokens
    /// @return Amount of tokens that can be released right now
    function computeReleasable() public view returns (uint256) {
        if (block.timestamp < cliffEnd) return 0;

        uint256 totalAllocation = IERC20(token).balanceOf(address(this)) + released;
        uint256 vested;

        if (block.timestamp >= vestingEnd) {
            vested = totalAllocation;
        } else {
            uint256 elapsed = block.timestamp - cliffEnd;
            vested = (totalAllocation * elapsed) / _vestingDuration;
        }

        // Red-team M4 / S2-F3 fix: clamp to 0 if external balance reduction
        // caused vested < released (prevents underflow revert → DoS).
        if (vested <= released) return 0;
        return vested - released;
    }

    /// @notice Get releasable amount (alias for computeReleasable)
    /// @return Amount of tokens that can be released right now
    function releasable() external view returns (uint256) {
        return computeReleasable();
    }

    /// @notice Get vested percentage in 18 decimals (100% = 1e18)
    /// @return Vested percentage as a fraction of 1e18
    function vestedPercentage() external view returns (uint256) {
        if (block.timestamp < cliffEnd) return 0;
        if (block.timestamp >= vestingEnd) return 1e18;

        uint256 elapsed = block.timestamp - cliffEnd;
        return (elapsed * 1e18) / _vestingDuration;
    }

    /// @notice Get total allocation (balance + already released)
    /// @return Total token allocation for this vesting contract
    function TOTAL_ALLOCATION() external view returns (uint256) {
        return IERC20(token).balanceOf(address(this)) + released;
    }

    /// @notice Get cliff duration in seconds
    /// @return The cliff duration in seconds
    function CLIFF_DURATION() external view returns (uint256) {
        return _cliffDuration;
    }

    /// @notice Get linear vesting duration in seconds (post-cliff)
    /// @return The vesting duration in seconds
    function VESTING_DURATION() external view returns (uint256) {
        return _vestingDuration;
    }
}
