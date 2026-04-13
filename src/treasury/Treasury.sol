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

    // --- Signer change timelock (red-team S3-F4 / C6 fix) ---
    /// @notice 48h delay between proposing a signer-set change and executing it.
    uint256 public constant SIGNER_CHANGE_DELAY = 48 hours;

    /// @notice Mapping from keccak256(kind, target) -> ready-at timestamp.
    ///         kind is "ADD", "REMOVE", or "THRESHOLD" encoded as a bytes32.
    mapping(bytes32 => uint256) private _signerChangeReadyAt;

    // --- M14: per-proposal pool targeting ---
    /// @notice Maps proposalId -> poolId for multi-pool spending.
    ///         If zero, defaults to TREASURY_POOL_ID for backward compatibility.
    mapping(uint256 => bytes32) private _proposalPoolId;

    // --- UUPS upgrade timelock (red-team C2/C5 fix) ---
    /// @notice 72h delay between scheduling a new implementation and executing the upgrade.
    uint256 public constant UPGRADE_DELAY = 72 hours;
    /// @notice 48h window after readyAt during which the upgrade must be executed.
    ///         Separate from EXECUTION_WINDOW (which governs spending proposals).
    ///         After this window the pending upgrade is considered stale and reverts (RH1 fix).
    uint256 public constant UPGRADE_EXECUTION_WINDOW = 48 hours;
    /// @notice Pending implementation queued via scheduleUpgrade.
    address public pendingUpgradeImpl;
    /// @notice Earliest block.timestamp at which the pending upgrade may execute.
    uint256 public pendingUpgradeReadyAt;

    // --- Gap for upgrades ---
    // [50]->[49] _signerChangeReadyAt (C6); [49]->[47] pendingUpgradeImpl+pendingUpgradeReadyAt (C2/C5);
    // [47]->[46] _proposalPoolId (M14).
    uint256[46] private _gap;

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

    /// @notice Propose a spending allocation from the default TREASURY_POOL_ID
    /// @param recipient The address that will receive the tokens
    /// @param amount The amount of tokens to spend
    /// @param purpose A description of the spending purpose
    /// @return proposalId The ID of the created proposal
    function proposeSpending(
        address recipient,
        uint256 amount,
        string calldata purpose
    ) external onlySigner returns (uint256 proposalId) {
        return _proposeSpending(recipient, amount, purpose, TREASURY_POOL_ID);
    }

    /// @notice Propose a spending allocation from a specific pool (M14 multi-pool expansion)
    /// @param recipient The address that will receive the tokens
    /// @param amount The amount of tokens to spend
    /// @param purpose A description of the spending purpose
    /// @param poolId The FundIsolation pool to withdraw from
    /// @return proposalId The ID of the created proposal
    function proposeSpendingFrom(
        address recipient,
        uint256 amount,
        string calldata purpose,
        bytes32 poolId
    ) external onlySigner returns (uint256 proposalId) {
        return _proposeSpending(recipient, amount, purpose, poolId);
    }

    /// @dev Internal implementation shared by proposeSpending and proposeSpendingFrom.
    function _proposeSpending(
        address recipient,
        uint256 amount,
        string calldata purpose,
        bytes32 poolId
    ) internal returns (uint256 proposalId) {
        if (recipient == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (poolId == bytes32(0)) revert ZeroAmount(); // poolId must not be empty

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

        _proposalPoolId[proposalId] = poolId;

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
    /// @dev Red-team S3-F5 (H5) fix: re-validate every stored signature against
    ///      the CURRENT signer set. A signature from a signer who has since been
    ///      removed (e.g. compromised key rotation) must not count toward the
    ///      threshold. Prior to this fix, a stale signature could tip a pending
    ///      proposal over the threshold even after the signer was kicked.
    /// @param proposalId The ID of the proposal to execute
    function executeSpending(uint256 proposalId) external {
        SpendingProposal storage proposal = _proposals[proposalId];

        // Check status
        if (proposal.status == ProposalStatus.Executed) revert ProposalAlreadyExecuted();
        if (proposal.status == ProposalStatus.Cancelled) revert ProposalCancelled();

        // Check signatures — only count signers still in the active signer set.
        address[] storage sigs = proposal.signatures;
        uint256 sigCount;
        uint256 sigLen = sigs.length;
        for (uint256 i; i < sigLen;) {
            if (_signerSet[sigs[i]]) {
                unchecked { ++sigCount; }
            }
            unchecked { ++i; }
        }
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

        // Interaction: withdraw from FundIsolation using the stored pool
        bytes32 poolId = _proposalPoolId[proposalId];
        if (poolId == bytes32(0)) poolId = TREASURY_POOL_ID; // backward compat for pre-M14 proposals
        IFundIsolation(fundIsolation).withdraw(poolId, proposal.recipient, proposal.amount);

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
    /// @dev Callable by anyone. Resets currentYearSpent and recalculates budget from totalAllocation.
    ///      Red-team M7 / S3-F9 fix: previously used IFundIsolation.getPoolBalance which could
    ///      be inflated by anyone depositing OPC into the Treasury pool. Now uses the immutable
    ///      totalAllocation set at initialize time (Constants.TREASURY_ALLOCATION = 300M OPC).
    function resetAnnualBudget() external {
        if (block.timestamp < yearStartTime + 365 days) {
            revert ProposalNotReady(yearStartTime + 365 days);
        }

        yearStartTime = block.timestamp;
        currentYearSpent = 0;
        _yearNumber += 1;

        // Recalculate budget from fixed totalAllocation (not inflatable pool balance)
        currentYearBudget = totalAllocation * MAX_ANNUAL_RELEASE_RATE / RATE_DENOMINATOR;

        emit AnnualBudgetReset(_yearNumber, currentYearBudget);
    }

    // ============ Signer Management (red-team S3-F4 / C6 fix: 48h timelock) ============
    //
    // Previously addSigner / removeSigner / updateThreshold were one-step
    // onlyOwner. A compromised 1-of-N Safe key (or even a non-malicious
    // wire-fraud social-engineering tx) could instantly mint attacker signers
    // or drop the threshold, then drain the Treasury via a normal proposal.
    //
    // Fixed pattern (per instructions §6 "simplified version"):
    //   1. owner calls propose{AddSigner,RemoveSigner,UpdateThreshold}(...)
    //   2. wait SIGNER_CHANGE_DELAY (48h)
    //   3. owner calls execute{AddSigner,RemoveSigner,UpdateThreshold}(...)
    //
    // Owner can also cancel{AddSigner,RemoveSigner,UpdateThreshold}(...)
    // at any time during the delay window.
    //
    // The direct (one-step) addSigner/removeSigner/updateThreshold entry
    // points have been REMOVED to prevent a future refactor from silently
    // reintroducing the bug.

    function _keyAdd(address signer) internal pure returns (bytes32) {
        return keccak256(abi.encode("ADD", signer));
    }

    function _keyRemove(address signer) internal pure returns (bytes32) {
        return keccak256(abi.encode("REMOVE", signer));
    }

    function _keyThreshold(uint256 newThreshold) internal pure returns (bytes32) {
        return keccak256(abi.encode("THRESHOLD", newThreshold));
    }

    function signerChangeReadyAt(bytes32 key) external view returns (uint256) {
        return _signerChangeReadyAt[key];
    }

    /// @notice Schedule adding a new signer. Caller (owner) must wait
    ///         SIGNER_CHANGE_DELAY before calling `executeAddSigner`.
    function proposeAddSigner(address signer) external onlyOwner {
        if (signer == address(0)) revert ZeroAddress();
        if (_signerSet[signer]) revert SignerAlreadyExists(signer);
        bytes32 key = _keyAdd(signer);
        _signerChangeReadyAt[key] = block.timestamp + SIGNER_CHANGE_DELAY;
        emit SignerChangeProposed(key, signer, 0, block.timestamp + SIGNER_CHANGE_DELAY);
    }

    function executeAddSigner(address signer) external onlyOwner {
        bytes32 key = _keyAdd(signer);
        uint256 readyAt = _signerChangeReadyAt[key];
        if (readyAt == 0) revert SignerChangeNotProposed(key);
        if (block.timestamp < readyAt) revert SignerChangeNotReady(key, readyAt, block.timestamp);
        if (_signerSet[signer]) revert SignerAlreadyExists(signer);

        delete _signerChangeReadyAt[key];
        _signerSet[signer] = true;
        signers.push(signer);

        emit SignerAdded(signer);
    }

    function cancelAddSigner(address signer) external onlyOwner {
        bytes32 key = _keyAdd(signer);
        if (_signerChangeReadyAt[key] == 0) revert SignerChangeNotProposed(key);
        delete _signerChangeReadyAt[key];
        emit SignerChangeCancelled(key);
    }

    /// @notice Schedule removing an existing signer.
    function proposeRemoveSigner(address signer) external onlyOwner {
        if (!_signerSet[signer]) revert SignerNotFound(signer);
        bytes32 key = _keyRemove(signer);
        _signerChangeReadyAt[key] = block.timestamp + SIGNER_CHANGE_DELAY;
        emit SignerChangeProposed(key, signer, 0, block.timestamp + SIGNER_CHANGE_DELAY);
    }

    function executeRemoveSigner(address signer) external onlyOwner {
        bytes32 key = _keyRemove(signer);
        uint256 readyAt = _signerChangeReadyAt[key];
        if (readyAt == 0) revert SignerChangeNotProposed(key);
        if (block.timestamp < readyAt) revert SignerChangeNotReady(key, readyAt, block.timestamp);
        if (!_signerSet[signer]) revert SignerNotFound(signer);

        uint256 newCount = signers.length - 1;
        if (newCount < MIN_SIGNERS) revert MinimumSignersRequired(MIN_SIGNERS);
        if (threshold > newCount) revert InvalidThreshold(threshold, newCount);

        delete _signerChangeReadyAt[key];
        _signerSet[signer] = false;

        // swap-and-pop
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

    function cancelRemoveSigner(address signer) external onlyOwner {
        bytes32 key = _keyRemove(signer);
        if (_signerChangeReadyAt[key] == 0) revert SignerChangeNotProposed(key);
        delete _signerChangeReadyAt[key];
        emit SignerChangeCancelled(key);
    }

    /// @notice Schedule a threshold change.
    function proposeUpdateThreshold(uint256 newThreshold) external onlyOwner {
        if (newThreshold < 1 || newThreshold > signers.length) {
            revert InvalidThreshold(newThreshold, signers.length);
        }
        bytes32 key = _keyThreshold(newThreshold);
        _signerChangeReadyAt[key] = block.timestamp + SIGNER_CHANGE_DELAY;
        emit SignerChangeProposed(key, address(0), newThreshold, block.timestamp + SIGNER_CHANGE_DELAY);
    }

    function executeUpdateThreshold(uint256 newThreshold) external onlyOwner {
        bytes32 key = _keyThreshold(newThreshold);
        uint256 readyAt = _signerChangeReadyAt[key];
        if (readyAt == 0) revert SignerChangeNotProposed(key);
        if (block.timestamp < readyAt) revert SignerChangeNotReady(key, readyAt, block.timestamp);
        if (newThreshold < 1 || newThreshold > signers.length) {
            revert InvalidThreshold(newThreshold, signers.length);
        }

        delete _signerChangeReadyAt[key];
        uint256 oldThreshold = threshold;
        threshold = newThreshold;

        emit ThresholdUpdated(oldThreshold, newThreshold);
    }

    function cancelUpdateThreshold(uint256 newThreshold) external onlyOwner {
        bytes32 key = _keyThreshold(newThreshold);
        if (_signerChangeReadyAt[key] == 0) revert SignerChangeNotProposed(key);
        delete _signerChangeReadyAt[key];
        emit SignerChangeCancelled(key);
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

    // ============ UUPS upgrade timelock ============

    /// @notice Schedule a new implementation. Red-team C5 (S3-F3) fix.
    ///         Must be called >= UPGRADE_DELAY before upgradeToAndCall.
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

    /// @notice UUPS upgrade authorization (enforces 72h timelock and 48h execution window).
    /// @dev RH1 fix: adds upper-bound check so a stale pending upgrade cannot be
    ///      executed months later, bypassing the 72h monitoring window.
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
