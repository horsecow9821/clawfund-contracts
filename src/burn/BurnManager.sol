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
contract BurnManager is Initializable, UUPSUpgradeable, OwnableUpgradeable, IBurnManager {

    // --- Constants ---
    uint256 public constant RATE_DENOMINATOR = 10_000;
    uint256 public constant MIN_BURN_RATE = Constants.MIN_BURN_RATE; // 10 (0.1%)

    // --- Storage ---
    IOPCToken public token;
    address public governance;
    uint256 public totalBurned;
    IBurnManager.BurnTier[5] private _tiers;

    /// @notice Authorized fee-router contract (e.g. M3 FeeRouter). Zero until set.
    /// @dev Red-team S1-F1 fix: burnFee now requires msg.sender == from OR msg.sender == feeRouter.
    address public feeRouter;

    // --- UUPS upgrade timelock (red-team C2/S2-F2 + C5/S3-F3 fix) ---
    /// @notice 72h delay between scheduling a new implementation and executing the upgrade.
    uint256 public constant UPGRADE_DELAY = 72 hours;
    /// @notice 48h window after readyAt during which the upgrade must be executed.
    ///         After this window the pending upgrade is considered stale and reverts (RH1 fix).
    uint256 public constant UPGRADE_EXECUTION_WINDOW = 48 hours;
    /// @notice Pending implementation queued via scheduleUpgrade. Consumed by _authorizeUpgrade.
    address public pendingUpgradeImpl;
    /// @notice Earliest block.timestamp at which the pending upgrade may execute.
    uint256 public pendingUpgradeReadyAt;

    // --- Gap for upgrades ---
    // Reduced [50]->[49] for feeRouter (C1) then [49]->[47] for
    // pendingUpgradeImpl + pendingUpgradeReadyAt (C2/C5).
    uint256[47] private _gap;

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
    /// @dev Access control (red-team S1-F1 fix): only `from` itself, or an authorized
    ///      fee-router, may trigger a burn on behalf of `from`. This prevents an
    ///      arbitrary attacker from torching any approver's tokens via BurnManager.
    function burnFee(address from, uint256 feeAmount) external returns (uint256 remaining) {
        if (feeAmount == 0) revert ZeroAmount();
        if (msg.sender != from && msg.sender != feeRouter) revert NotAuthorized();

        uint256 rate = getCurrentBurnRate();
        uint256 burnAmount = (feeAmount * rate) / RATE_DENOMINATOR;

        if (burnAmount > 0) {
            totalBurned += burnAmount; // effects before interactions
            token.burnFrom(from, burnAmount);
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

        // Validate all rates: MIN_BURN_RATE <= rate <= RATE_DENOMINATOR
        // Red-team M2 / S1-F6 fix: without the upper bound, a rate > 10_000
        // causes burnAmount > feeAmount → underflow → permanent DoS of the
        // burn path. A rate of 10_000 (100%) burns the entire feeAmount.
        for (uint256 i; i < 5;) {
            if (rates[i] < MIN_BURN_RATE || rates[i] > RATE_DENOMINATOR) revert InvalidRates();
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
    /// @dev Red-team M1 / S1-F5 fix: NatSpec said "one-time" but code had no guard.
    ///      Now a second call reverts with GovernanceAlreadySet.
    /// @param _governance The governance contract address
    function setGovernance(address _governance) external onlyOwner {
        if (_governance == address(0)) revert ZeroAddress();
        if (governance != address(0)) revert GovernanceAlreadySet();
        governance = _governance;
        emit GovernanceSet(_governance);
    }

    /// @notice Set authorized fee-router contract (owner only, one-time setter).
    /// @param _feeRouter The FeeRouter contract address (e.g. M3 FeeRouter)
    /// @dev Red-team S1-F1 fix: once set, this router may invoke `burnFee(from, ...)`
    ///      on behalf of any `from`. Until set, only self-burns are possible.
    function setFeeRouter(address _feeRouter) external onlyOwner {
        if (_feeRouter == address(0)) revert ZeroAddress();
        if (feeRouter != address(0)) revert FeeRouterAlreadySet();
        feeRouter = _feeRouter;
        emit FeeRouterSet(_feeRouter);
    }

    // ============ UUPS upgrade timelock ============

    /// @notice Schedule a new implementation. Must be called >= UPGRADE_DELAY
    ///         before executing the upgrade via upgradeToAndCall.
    /// @dev Red-team C2/C5 fix. Prevents a compromised 1-of-2 Safe signing
    ///      key from draining this contract in a single tx via malicious
    ///      upgradeToAndCall. Owner must announce the new impl on-chain
    ///      72h in advance, giving off-chain monitors time to alert.
    function scheduleUpgrade(address newImpl) external onlyOwner {
        if (newImpl == address(0)) revert ZeroAddress();
        if (pendingUpgradeImpl != address(0)) revert UpgradeAlreadyScheduled();
        pendingUpgradeImpl = newImpl;
        pendingUpgradeReadyAt = block.timestamp + UPGRADE_DELAY;
        emit UpgradeScheduled(newImpl, pendingUpgradeReadyAt);
    }

    /// @notice Cancel a previously scheduled upgrade.
    function cancelUpgrade() external onlyOwner {
        address oldPending = pendingUpgradeImpl;
        if (oldPending == address(0)) revert UpgradeNotScheduled();
        pendingUpgradeImpl = address(0);
        pendingUpgradeReadyAt = 0;
        emit UpgradeCancelled(oldPending);
    }

    /// @notice UUPS upgrade authorization (enforces timelock and execution window).
    /// @dev RH1 fix: adds upper-bound check so a stale pending upgrade cannot be
    ///      executed months later, bypassing the 72h monitoring window.
    /// @param newImplementation The new implementation address
    function _authorizeUpgrade(address newImplementation) internal override onlyOwner {
        address pending = pendingUpgradeImpl;
        if (pending == address(0)) revert UpgradeNotScheduled();
        if (pending != newImplementation) revert UpgradeImplementationMismatch(pending, newImplementation);
        if (block.timestamp < pendingUpgradeReadyAt) {
            revert UpgradeNotReady(pendingUpgradeReadyAt, block.timestamp);
        }
        if (block.timestamp > pendingUpgradeReadyAt + UPGRADE_EXECUTION_WINDOW) {
            revert UpgradeExpired();
        }
        pendingUpgradeImpl = address(0);
        pendingUpgradeReadyAt = 0;
    }
}
