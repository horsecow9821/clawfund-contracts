// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IOPCToken} from "./IOPCToken.sol";

/// @title IBurnManager - Dynamic Burn Rate Manager Interface
/// @notice 5-tier dynamic burn rate based on circulating supply
interface IBurnManager {
    // ============ Events ============
    event FeeBurned(address indexed from, uint256 feeAmount, uint256 burnAmount, uint256 burnRate);
    event ThresholdsUpdated(uint256[5] thresholds, uint256[5] rates, address indexed updater);
    event GovernanceSet(address indexed governance);
    event FeeRouterSet(address indexed feeRouter);
    // UUPS upgrade timelock (C2/C5)
    event UpgradeScheduled(address indexed newImpl, uint256 readyAt);
    event UpgradeCancelled(address indexed oldPendingImpl);

    // ============ Errors ============
    error NotGovernance();
    error NotAuthorized();
    error ZeroAmount();
    error InvalidThresholds();
    error InvalidRates();
    error ZeroAddress();
    error FeeRouterAlreadySet();
    // Red-team M1 / S1-F5: setGovernance one-time guard
    error GovernanceAlreadySet();
    // UUPS upgrade timelock (C2/C5)
    error UpgradeNotScheduled();
    error UpgradeAlreadyScheduled();
    error UpgradeImplementationMismatch(address expected, address got);
    error UpgradeNotReady(uint256 readyAt, uint256 nowTs);
    // RH1: upgrade execution window — stale pending upgrades cannot be executed
    error UpgradeExpired();

    // ============ Structs ============
    struct BurnTier {
        uint256 threshold;
        uint256 rate;
    }

    // ============ State Queries ============
    function RATE_DENOMINATOR() external view returns (uint256);
    function MIN_BURN_RATE() external view returns (uint256);
    function token() external view returns (IOPCToken);
    function governance() external view returns (address);
    function feeRouter() external view returns (address);
    function totalBurned() external view returns (uint256);
    function getTiers() external view returns (BurnTier[5] memory);
    function getCurrentBurnRate() external view returns (uint256);

    // ============ Functions ============
    function burnFee(address from, uint256 feeAmount) external returns (uint256 remaining);
    function updateThresholds(uint256[5] calldata thresholds, uint256[5] calldata rates) external;
    function setGovernance(address _governance) external;
    function setFeeRouter(address _feeRouter) external;

    // ============ UUPS ============
    function initialize(address _token) external;
}
