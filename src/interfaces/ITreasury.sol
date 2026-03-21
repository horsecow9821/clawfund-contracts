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
    function signProposal(uint256 proposalId) external;
    function executeSpending(uint256 proposalId) external;
    function cancelSpending(uint256 proposalId) external;
    function addSigner(address signer) external;
    function removeSigner(address signer) external;
    function updateThreshold(uint256 newThreshold) external;
    function resetAnnualBudget() external;

    // ============ UUPS ============
    function initialize(address _token, address _fundIsolation, address[] calldata _initialSigners, uint256 _threshold) external;
}
