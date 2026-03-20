// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {IOPCToken} from "../interfaces/IOPCToken.sol";
import {IBurnManager} from "../interfaces/IBurnManager.sol";
import {Constants} from "../libraries/Constants.sol";

/// @title BurnManager - Dynamic Burn Rate Manager (UUPS Upgradeable)
/// @notice 5-tier dynamic burn rate based on circulating supply
contract BurnManager is Initializable, UUPSUpgradeable, OwnableUpgradeable {
    // --- Errors ---
    error NotGovernance();
    error ZeroAmount();
    error InvalidThresholds();
    error InvalidRates();
    error ZeroAddress();

    // --- Events ---
    event FeeBurned(address indexed from, uint256 feeAmount, uint256 burnAmount, uint256 burnRate);
    event ThresholdsUpdated(uint256[5] thresholds, uint256[5] rates, address indexed updater);
    event GovernanceSet(address indexed governance);

    // --- Constants ---
    uint256 public constant RATE_DENOMINATOR = 10_000;
    uint256 public constant MIN_BURN_RATE = Constants.MIN_BURN_RATE; // 10 (0.1%)

    // --- Storage ---
    IOPCToken public token;
    address public governance;
    uint256 public totalBurned;
    IBurnManager.BurnTier[5] private _tiers;

    // --- Gap for upgrades ---
    uint256[50] private __gap;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice Initialize the BurnManager with token address and default tiers
    /// @param _token The OPCToken contract address
    function initialize(address _token) external initializer {
        if (_token == address(0)) revert ZeroAddress();

        __Ownable_init(msg.sender);
        __UUPSUpgradeable_init();

        token = IOPCToken(_token);

        // Initialize default tiers
        _tiers[0] = IBurnManager.BurnTier(Constants.BURN_TIER_0_THRESHOLD, Constants.BURN_RATE_TIER_0);
        _tiers[1] = IBurnManager.BurnTier(Constants.BURN_TIER_1_THRESHOLD, Constants.BURN_RATE_TIER_1);
        _tiers[2] = IBurnManager.BurnTier(Constants.BURN_TIER_2_THRESHOLD, Constants.BURN_RATE_TIER_2);
        _tiers[3] = IBurnManager.BurnTier(Constants.BURN_TIER_3_THRESHOLD, Constants.BURN_RATE_TIER_3);
        _tiers[4] = IBurnManager.BurnTier(0, Constants.BURN_RATE_TIER_4);
    }

    /// @notice Process fee burn: calculate burn amount based on current tier, burn tokens
    /// @param from The address whose tokens will be burned
    /// @param feeAmount The total fee amount to process
    /// @return remaining The amount remaining after burn
    function burnFee(address from, uint256 feeAmount) external returns (uint256 remaining) {
        if (feeAmount == 0) revert ZeroAmount();

        uint256 rate = getCurrentBurnRate();
        uint256 burnAmount = (feeAmount * rate) / RATE_DENOMINATOR;

        if (burnAmount > 0) {
            token.burnFrom(from, burnAmount);
            totalBurned += burnAmount;
        }

        remaining = feeAmount - burnAmount;
        emit FeeBurned(from, feeAmount, burnAmount, rate);
    }

    /// @notice Get current burn rate based on circulating supply
    /// @return The current burn rate in basis points
    function getCurrentBurnRate() public view returns (uint256) {
        uint256 circulating = token.circulatingSupply();

        for (uint256 i; i < 5;) {
            if (circulating > _tiers[i].threshold) {
                return _tiers[i].rate;
            }
            unchecked {
                ++i;
            }
        }
        // Should never reach here, but return minimum rate as safety
        return MIN_BURN_RATE;
    }

    /// @notice Get all tier configurations
    /// @return All 5 burn tiers
    function getTiers() external view returns (IBurnManager.BurnTier[5] memory) {
        return _tiers;
    }

    /// @notice Update burn thresholds and rates (governance only)
    /// @param thresholds New threshold values (must be strictly decreasing)
    /// @param rates New rate values (must all be >= MIN_BURN_RATE)
    function updateThresholds(uint256[5] calldata thresholds, uint256[5] calldata rates) external {
        if (msg.sender != governance) revert NotGovernance();

        // Validate thresholds are strictly decreasing
        for (uint256 i; i < 4;) {
            if (thresholds[i] <= thresholds[i + 1]) revert InvalidThresholds();
            unchecked {
                ++i;
            }
        }

        // Validate all rates >= MIN_BURN_RATE
        for (uint256 i; i < 5;) {
            if (rates[i] < MIN_BURN_RATE) revert InvalidRates();
            unchecked {
                ++i;
            }
        }

        for (uint256 i; i < 5;) {
            _tiers[i] = IBurnManager.BurnTier(thresholds[i], rates[i]);
            unchecked {
                ++i;
            }
        }

        emit ThresholdsUpdated(thresholds, rates, msg.sender);
    }

    /// @notice Set governance contract address (owner only, one-time setter)
    /// @param _governance The governance contract address
    function setGovernance(address _governance) external onlyOwner {
        if (_governance == address(0)) revert ZeroAddress();
        governance = _governance;
        emit GovernanceSet(_governance);
    }

    /// @notice UUPS upgrade authorization
    /// @param newImplementation The new implementation address
    function _authorizeUpgrade(address newImplementation) internal override onlyOwner {}
}
