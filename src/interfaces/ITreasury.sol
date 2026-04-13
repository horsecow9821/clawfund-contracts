// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title ITreasury - Ecosystem Fund Treasury Interface
/// @notice Manages 30% ecosystem fund (300M OPC) with multisig + timelock + annual budget
interface ITreasury {
    // ============ Events ============
    event SpendingProposed(uint256 indexed proposalId, address indexed recipient, uint256 amount, string purpose, uint256 executeAfter);
    event SpendingExecuted(uint256 indexed proposalId);
    event SpendingCancelled(uint256 indexed proposalId);
    event AnnualBudgetReset(uint256 year, uint256 budgetAmount);
    event SignerAdded(address indexed signer);
    event SignerRemoved(address indexed signer);
    event ThresholdUpdated(uint256 oldThreshold, uint256 newThreshold);
    event TreasuryInitialized(address token, address fundIsolation, uint256 threshold, uint256 signerCount);
    /// @dev Red-team S3-F4 (C6) fix: signer-change timelock.
    event SignerChangeProposed(bytes32 indexed key, address indexed target, uint256 newThreshold, uint256 readyAt);
    event SignerChangeCancelled(bytes32 indexed key);
    /// @dev Red-team C2/C5 fix: UUPS upgrade timelock.
    event UpgradeScheduled(address indexed newImpl, uint256 readyAt);
    event UpgradeCancelled(address indexed oldPendingImpl);

    // ============ Errors ============
    error NotSigner();
    error NotEnoughSignatures(uint256 required, uint256 received);
    error AnnualBudgetExceeded(uint256 remaining, uint256 requested);
    error ProposalNotReady(uint256 executeAfter);
    error ProposalExpired(uint256 expiry);
    error ProposalAlreadyExecuted();
    error ProposalCancelled();
    error AlreadySigned(address signer);
    error InvalidThreshold(uint256 threshold, uint256 signerCount);
    error ZeroAddress();
    error ZeroAmount();
    error SignerAlreadyExists(address signer);
    error SignerNotFound(address signer);
    error MinimumSignersRequired(uint256 minimum);
    /// @dev Red-team S3-F4 (C6) fix: signer-change timelock.
    error SignerChangeNotProposed(bytes32 key);
    error SignerChangeNotReady(bytes32 key, uint256 readyAt, uint256 now_);
    /// @dev Red-team C2/C5 fix: UUPS upgrade timelock.
    error UpgradeNotScheduled();
    error UpgradeAlreadyScheduled();
    error UpgradeImplementationMismatch(address expected, address got);
    error UpgradeNotReady(uint256 readyAt, uint256 nowTs);
    // RH1: upgrade execution window — stale pending upgrades cannot be executed
    error UpgradeExpired();

    // ============ Enums ============
    enum ProposalStatus {
        Pending,
        Executed,
        Cancelled,
        Expired
    }

    // ============ Structs ============
    struct SpendingProposal {
        address recipient;
        uint256 amount;
        string purpose;
        uint256 proposedAt;
        uint256 executeAfter;
        uint256 expiresAt;
        ProposalStatus status;
        address[] signatures;
    }

    // ============ Constants ============
    function MAX_ANNUAL_RELEASE_RATE() external view returns (uint256);
    function RATE_DENOMINATOR() external view returns (uint256);
    function TIMELOCK() external view returns (uint256);
    function EXECUTION_WINDOW() external view returns (uint256);

    // ============ State Queries ============
    function token() external view returns (address);
    function fundIsolation() external view returns (address);
    function totalAllocation() external view returns (uint256);
    function currentYearSpent() external view returns (uint256);
    function currentYearBudget() external view returns (uint256);
    function yearStartTime() external view returns (uint256);
    function signers(uint256 index) external view returns (address);
    function signerCount() external view returns (uint256);
    function threshold() external view returns (uint256);
    function isSigner(address account) external view returns (bool);
    function getProposal(uint256 proposalId) external view returns (SpendingProposal memory);
    function proposalCount() external view returns (uint256);

    // ============ Functions ============
    function proposeSpending(address recipient, uint256 amount, string calldata purpose) external returns (uint256 proposalId);
    function proposeSpendingFrom(address recipient, uint256 amount, string calldata purpose, bytes32 poolId) external returns (uint256 proposalId);
    function signProposal(uint256 proposalId) external;
    function executeSpending(uint256 proposalId) external;
    function cancelSpending(uint256 proposalId) external;
    // Red-team S3-F4 (C6) fix: signer-change ops are now 2-step with 48h timelock.
    function proposeAddSigner(address signer) external;
    function executeAddSigner(address signer) external;
    function cancelAddSigner(address signer) external;
    function proposeRemoveSigner(address signer) external;
    function executeRemoveSigner(address signer) external;
    function cancelRemoveSigner(address signer) external;
    function proposeUpdateThreshold(uint256 newThreshold) external;
    function executeUpdateThreshold(uint256 newThreshold) external;
    function cancelUpdateThreshold(uint256 newThreshold) external;
    function resetAnnualBudget() external;

    // ============ UUPS ============
    function initialize(address _token, address _fundIsolation, address[] calldata _initialSigners, uint256 _threshold) external;
}
