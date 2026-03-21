// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {IFundIsolation} from "../interfaces/IFundIsolation.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {Constants} from "../libraries/Constants.sol";

/// @title Treasury - Ecosystem Fund Treasury with Multisig and Annual Budget Cap (UUPS Upgradeable)
/// @notice Manages 300M OPC ecosystem fund with multisig spending proposals and 5% annual budget cap
contract Treasury is Initializable, UUPSUpgradeable, OwnableUpgradeable, ITreasury {
    // --- Constants ---
    uint256 public constant MAX_ANNUAL_RELEASE_RATE = Constants.MAX_ANNUAL_RELEASE_RATE; // 500 (5%)
    uint256 public constant RATE_DENOMINATOR = 10_000;
    uint256 public constant TIMELOCK = 48 hours;
    uint256 public constant EXECUTION_WINDOW = 72 hours;
    uint256 public constant MIN_SIGNERS = 2;

    bytes32 public constant TREASURY_POOL_ID = keccak256("M1_Treasury");

    // --- Storage ---
    address public token;
    address public fundIsolation;
    uint256 public totalAllocation;
    uint256 public currentYearSpent;
    uint256 public currentYearBudget;
    uint256 public yearStartTime;
    uint256 public threshold;
    uint256 private _yearNumber;

    address[] public signers;
    mapping(address => bool) private _signerSet;

    SpendingProposal[] private _proposals;

    // --- Gap for upgrades ---
    uint256[50] private _gap;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    // ============ Initializer ============

    /// @notice Initialize the Treasury contract
    /// @param _token The OPC token contract address
    /// @param _fundIsolation The FundIsolation contract address
    /// @param _initialSigners Array of initial signer addresses
    /// @param _threshold Number of required signatures for proposal execution
    function initialize(
        address _token,
        address _fundIsolation,
        address[] calldata _initialSigners,
        uint256 _threshold
    ) external initializer {
        if (_token == address(0)) revert ZeroAddress();
        if (_fundIsolation == address(0)) revert ZeroAddress();
        if (_initialSigners.length < MIN_SIGNERS) revert MinimumSignersRequired(MIN_SIGNERS);
        if (_threshold < 1) revert InvalidThreshold(_threshold, _initialSigners.length);
        if (_threshold > _initialSigners.length) revert InvalidThreshold(_threshold, _initialSigners.length);

        __Ownable_init(msg.sender);
        __UUPSUpgradeable_init();

        token = _token;
        fundIsolation = _fundIsolation;
        threshold = _threshold;
        totalAllocation = Constants.TREASURY_ALLOCATION;
        yearStartTime = block.timestamp;
        _yearNumber = 1;
        currentYearBudget = totalAllocation * MAX_ANNUAL_RELEASE_RATE / RATE_DENOMINATOR;

        for (uint256 i; i < _initialSigners.length;) {
            address signer = _initialSigners[i];
            if (signer == address(0)) revert ZeroAddress();
            if (_signerSet[signer]) revert SignerAlreadyExists(signer);
            _signerSet[signer] = true;
            signers.push(signer);
            unchecked {
                ++i;
            }
        }

        emit TreasuryInitialized(_token, _fundIsolation, _threshold, _initialSigners.length);
    }

    // ============ Modifiers ============

    modifier onlySigner() {
        if (!_signerSet[msg.sender]) revert NotSigner();
        _;
    }

    // ============ Spending Proposals ============

    /// @notice Propose a spending allocation from the treasury
    /// @param recipient The address that will receive the tokens
    /// @param amount The amount of tokens to spend
    /// @param purpose A description of the spending purpose
    /// @return proposalId The ID of the created proposal
    function proposeSpending(
        address recipient,
        uint256 amount,
        string calldata purpose
    ) external onlySigner returns (uint256 proposalId) {
        if (recipient == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();

        uint256 executeAfter = block.timestamp + TIMELOCK;
        uint256 expiresAt = executeAfter + EXECUTION_WINDOW;

        proposalId = _proposals.length;

        _proposals.push();
        SpendingProposal storage proposal = _proposals[proposalId];
        proposal.recipient = recipient;
        proposal.amount = amount;
        proposal.purpose = purpose;
        proposal.proposedAt = block.timestamp;
        proposal.executeAfter = executeAfter;
        proposal.expiresAt = expiresAt;
        proposal.status = ProposalStatus.Pending;
        proposal.signatures.push(msg.sender);

        emit SpendingProposed(proposalId, recipient, amount, purpose, executeAfter);
    }

    /// @notice Sign a pending spending proposal
    /// @param proposalId The ID of the proposal to sign
    function signProposal(uint256 proposalId) external onlySigner {
        SpendingProposal storage proposal = _proposals[proposalId];

        if (proposal.status == ProposalStatus.Executed) revert ProposalAlreadyExecuted();
        if (proposal.status == ProposalStatus.Cancelled) revert ProposalCancelled();

        // Check for double-signing
        address[] storage sigs = proposal.signatures;
        for (uint256 i; i < sigs.length;) {
            if (sigs[i] == msg.sender) revert AlreadySigned(msg.sender);
            unchecked {
                ++i;
            }
        }

        sigs.push(msg.sender);
    }

    /// @notice Execute a spending proposal after all conditions are met
    /// @param proposalId The ID of the proposal to execute
    function executeSpending(uint256 proposalId) external {
        SpendingProposal storage proposal = _proposals[proposalId];

        // Check status
        if (proposal.status == ProposalStatus.Executed) revert ProposalAlreadyExecuted();
        if (proposal.status == ProposalStatus.Cancelled) revert ProposalCancelled();

        // Check signatures
        uint256 sigCount = proposal.signatures.length;
        if (sigCount < threshold) revert NotEnoughSignatures(threshold, sigCount);

        // Check timelock
        if (block.timestamp < proposal.executeAfter) revert ProposalNotReady(proposal.executeAfter);

        // Check expiry
        if (block.timestamp > proposal.expiresAt) revert ProposalExpired(proposal.expiresAt);

        // Check annual budget
        uint256 remaining = currentYearBudget - currentYearSpent;
        if (proposal.amount > remaining) revert AnnualBudgetExceeded(remaining, proposal.amount);

        // Effects
        proposal.status = ProposalStatus.Executed;
        currentYearSpent += proposal.amount;

        // Interaction: withdraw from FundIsolation
        IFundIsolation(fundIsolation).withdraw(TREASURY_POOL_ID, proposal.recipient, proposal.amount);

        emit SpendingExecuted(proposalId);
    }

    /// @notice Cancel a pending spending proposal
    /// @param proposalId The ID of the proposal to cancel
    function cancelSpending(uint256 proposalId) external onlySigner {
        SpendingProposal storage proposal = _proposals[proposalId];

        if (proposal.status == ProposalStatus.Executed) revert ProposalAlreadyExecuted();
        if (proposal.status == ProposalStatus.Cancelled) revert ProposalCancelled();

        proposal.status = ProposalStatus.Cancelled;

        emit SpendingCancelled(proposalId);
    }

    // ============ Annual Budget ============

    /// @notice Reset the annual budget when a year has elapsed
    /// @dev Callable by anyone. Resets currentYearSpent and recalculates budget from remaining pool balance.
    function resetAnnualBudget() external {
        if (block.timestamp < yearStartTime + 365 days) {
            revert ProposalNotReady(yearStartTime + 365 days);
        }

        yearStartTime = block.timestamp;
        currentYearSpent = 0;
        _yearNumber += 1;

        // Recalculate budget from remaining FundIsolation pool balance
        uint256 poolBalance = IFundIsolation(fundIsolation).getPoolBalance(TREASURY_POOL_ID);
        currentYearBudget = poolBalance * MAX_ANNUAL_RELEASE_RATE / RATE_DENOMINATOR;

        emit AnnualBudgetReset(_yearNumber, currentYearBudget);
    }

    // ============ Signer Management ============

    /// @notice Add a new signer
    /// @param signer The address to add as a signer
    function addSigner(address signer) external onlyOwner {
        if (signer == address(0)) revert ZeroAddress();
        if (_signerSet[signer]) revert SignerAlreadyExists(signer);

        _signerSet[signer] = true;
        signers.push(signer);

        emit SignerAdded(signer);
    }

    /// @notice Remove a signer
    /// @param signer The address to remove from signers
    function removeSigner(address signer) external onlyOwner {
        if (!_signerSet[signer]) revert SignerNotFound(signer);

        uint256 newCount = signers.length - 1;
        if (newCount < MIN_SIGNERS) revert MinimumSignersRequired(MIN_SIGNERS);
        if (threshold > newCount) revert InvalidThreshold(threshold, newCount);

        _signerSet[signer] = false;

        // Find and remove from array (swap and pop)
        for (uint256 i; i < signers.length;) {
            if (signers[i] == signer) {
                signers[i] = signers[signers.length - 1];
                signers.pop();
                break;
            }
            unchecked {
                ++i;
            }
        }

        emit SignerRemoved(signer);
    }

    /// @notice Update the required signature threshold
    /// @param newThreshold The new threshold value
    function updateThreshold(uint256 newThreshold) external onlyOwner {
        if (newThreshold < 1 || newThreshold > signers.length) {
            revert InvalidThreshold(newThreshold, signers.length);
        }

        uint256 oldThreshold = threshold;
        threshold = newThreshold;

        emit ThresholdUpdated(oldThreshold, newThreshold);
    }

    // ============ View Functions ============

    /// @notice Check if an address is a signer
    /// @param account The address to check
    /// @return True if the address is a signer
    function isSigner(address account) external view returns (bool) {
        return _signerSet[account];
    }

    /// @notice Get the total number of signers
    /// @return The number of signers
    function signerCount() external view returns (uint256) {
        return signers.length;
    }

    /// @notice Get a spending proposal by ID
    /// @param proposalId The proposal ID
    /// @return The spending proposal struct
    function getProposal(uint256 proposalId) external view returns (SpendingProposal memory) {
        return _proposals[proposalId];
    }

    /// @notice Get the total number of proposals
    /// @return The number of proposals
    function proposalCount() external view returns (uint256) {
        return _proposals.length;
    }

    // ============ UUPS ============

    /// @notice UUPS upgrade authorization
    /// @param newImplementation The new implementation address
    function _authorizeUpgrade(address newImplementation) internal override onlyOwner {}
}
