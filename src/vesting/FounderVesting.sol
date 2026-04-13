// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IFounderVesting} from "../interfaces/IFounderVesting.sol";

/// @title FounderVesting - Founder Token Vesting
/// @notice 1-year cliff + 12-month linear vesting for founder allocation (100M OPC)
contract FounderVesting is IFounderVesting {
    using SafeERC20 for IERC20;

    // --- Immutables ---
    IERC20 public immutable token;
    address public immutable beneficiary;
    uint256 public immutable startTime;
    uint256 public immutable cliffEnd;
    uint256 public immutable vestingEnd;
    uint256 public immutable cliffDuration;
    uint256 public immutable vestingDuration;

    // --- State ---
    uint256 public released;

    constructor(address _token, address _beneficiary, uint256 _cliffDuration, uint256 _vestingDuration) {
        if (_token == address(0)) revert ZeroAddress();
        if (_beneficiary == address(0)) revert ZeroAddress();
        if (_vestingDuration == 0) revert ZeroVestingDuration();

        token = IERC20(_token);
        beneficiary = _beneficiary;
        startTime = block.timestamp;
        cliffDuration = _cliffDuration;
        vestingDuration = _vestingDuration;
        cliffEnd = block.timestamp + _cliffDuration;
        vestingEnd = block.timestamp + _cliffDuration + _vestingDuration;
    }

    /// @notice Release vested tokens to beneficiary
    function release() external {
        if (msg.sender != beneficiary) revert NotBeneficiary();
        if (block.timestamp < cliffEnd) revert CliffNotReached(cliffEnd, block.timestamp);

        uint256 amount = computeReleasable();
        if (amount == 0) revert NothingToRelease();

        released += amount;
        token.safeTransfer(beneficiary, amount);
        emit TokensReleased(beneficiary, amount);
    }

    /// @notice Compute currently releasable amount
    /// @return Amount of tokens that can be released now
    function computeReleasable() public view returns (uint256) {
        if (block.timestamp < cliffEnd) return 0;

        uint256 totalAllocation = token.balanceOf(address(this)) + released;
        uint256 vested;

        if (block.timestamp >= vestingEnd) {
            vested = totalAllocation;
        } else {
            uint256 elapsed = block.timestamp - cliffEnd;
            vested = (totalAllocation * elapsed) / vestingDuration;
        }

        // Red-team M4 / S2-F3 fix: if the contract's token balance was
        // externally reduced (e.g., burn), totalAllocation could shrink
        // such that vested < released. Clamp to 0 rather than underflow
        // revert — the tokens are gone, nothing more can be released.
        if (vested <= released) return 0;
        return vested - released;
    }

    /// @notice Get releasable amount (alias for computeReleasable)
    /// @return Amount of tokens that can be released now
    function releasable() external view returns (uint256) {
        return computeReleasable();
    }

    /// @notice Get vested percentage in 18 decimals (100% = 1e18)
    /// @return Vested percentage as a fraction of 1e18
    function vestedPercentage() external view returns (uint256) {
        if (block.timestamp < cliffEnd) return 0;
        if (block.timestamp >= vestingEnd) return 1e18;

        uint256 elapsed = block.timestamp - cliffEnd;
        return (elapsed * 1e18) / vestingDuration;
    }

    /// @notice Get total allocation (including already released)
    /// @return Total token allocation for this vesting contract
    function TOTAL_ALLOCATION() external view returns (uint256) {
        return token.balanceOf(address(this)) + released;
    }

    /// @notice Get cliff duration
    /// @return The cliff duration in seconds
    function CLIFF_DURATION() external view returns (uint256) {
        return cliffDuration;
    }

    /// @notice Get vesting duration (post-cliff linear period)
    /// @return The vesting duration in seconds
    function VESTING_DURATION() external view returns (uint256) {
        return vestingDuration;
    }
}
