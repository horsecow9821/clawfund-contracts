// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IFundIsolation} from "../interfaces/IFundIsolation.sol";

/// @title FundIsolation - 12 Isolated Fund Pools with Triple-Lock Cross-Pool Transfers (UUPS Upgradeable)
/// @notice Manages isolated fund pools with strict access control and triple-condition cross-pool transfer protection
contract FundIsolation is Initializable, UUPSUpgradeable, OwnableUpgradeable, IFundIsolation {
    using SafeERC20 for IERC20;

    // --- Constants ---
    uint256 public constant MIN_TIMELOCK = 48 hours;
    uint256 public constant EXECUTION_WINDOW = 72 hours;
    /// @notice Red-team H8 / S3-F8 fix: the Treasury pool's manager is
    ///         hard-coupled to the Treasury contract forever. Any attempt
    ///         (even via governance) to rotate TREASURY_POOL_ID's manager
    ///         is rejected with TreasuryPoolManagerImmutable. This removes
    ///         the privilege-cliff where a single governance key could
    ///         brick the ecosystem fund by pointing the pool elsewhere.
    bytes32 public constant TREASURY_POOL_ID = keccak256("M1_Treasury");

    // --- Storage ---
    address public token;
    address public multisig;
    uint256 public timelock;
    mapping(bytes32 => Pool) private _pools;
    CrossPoolTransfer[] private _transfers;
    address public governance; // V2: consumes one gap slot

    // --- UUPS upgrade timelock (red-team C2/S2-F2 + C5/S3-F3 fix) ---
    /// @notice 72h delay between scheduling a new implementation and executing the upgrade.
    uint256 public constant UPGRADE_DELAY = 72 hours;
    /// @notice 48h window after readyAt during which the upgrade must be executed.
    ///         Separate from EXECUTION_WINDOW (which governs cross-pool transfers).
    ///         After this window the pending upgrade is considered stale and reverts (RH1 fix).
    uint256 public constant UPGRADE_EXECUTION_WINDOW = 48 hours;
    /// @notice Pending implementation queued via scheduleUpgrade. Consumed by _authorizeUpgrade.
    address public pendingUpgradeImpl;
    /// @notice Earliest block.timestamp at which the pending upgrade may execute.
    uint256 public pendingUpgradeReadyAt;

    // --- Gap for upgrades ---
    // [50]->[49] governance(V2); [49]->[47] pendingUpgradeImpl+pendingUpgradeReadyAt (C2/C5).
    uint256[47] private _gap;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice Initialize the FundIsolation contract
    /// @param _token The OPC token contract address
    /// @param _multisig The multisig address for cross-pool transfer proposals
    /// @param _timelock The initial timelock duration (must be >= MIN_TIMELOCK)
    function initialize(address _token, address _multisig, uint256 _timelock) external initializer {
        if (_token == address(0)) revert ZeroAddress();
        if (_multisig == address(0)) revert ZeroAddress();
        if (_timelock < MIN_TIMELOCK) revert TimelockTooShort(MIN_TIMELOCK);

        __Ownable_init(msg.sender);
        __UUPSUpgradeable_init();

        token = _token;
        multisig = _multisig;
        timelock = _timelock;

        emit FundIsolationInitialized(_token, _multisig, _timelock);
    }

    // ============ Modifiers ============

    modifier onlyMultisig() {
        if (msg.sender != multisig) revert NotMultisig();
        _;
    }

    /// @dev Red-team S3-F1 / S3-F2 fix: admin ops on pool manager and
    ///      community-vote mark are gated on the live governance contract,
    ///      NOT on owner(). Before setGovernance is called these paths are
    ///      unreachable (governance == 0), which is the intended M1-only
    ///      posture — no legitimate reason to rotate pool managers or
    ///      forge community votes before M2 goes live.
    modifier onlyGovernance() {
        if (governance == address(0) || msg.sender != governance) revert NotAuthorized();
        _;
    }

    modifier poolExists(bytes32 poolId) {
        if (!_pools[poolId].exists) revert PoolNotFound(poolId);
        _;
    }

    // ============ Pool Management ============

    /// @notice Register a new fund pool
    /// @param poolId The unique pool identifier (keccak256 of pool name)
    /// @param name The human-readable pool name
    /// @param manager The address authorized to withdraw from this pool
    function registerPool(bytes32 poolId, string calldata name, address manager) external onlyOwner {
        if (manager == address(0)) revert ZeroAddress();
        if (_pools[poolId].exists) revert PoolAlreadyExists(poolId);

        _pools[poolId] = Pool({name: name, manager: manager, balance: 0, exists: true});

        emit PoolRegistered(poolId, name, manager);
    }

    /// @notice Deposit tokens into a pool. Anyone can deposit; caller must approve first.
    /// @dev Red-team M9 / S3-F11 fix: previously credited `amount` before transfer, which
    ///      overcounts for fee-on-transfer tokens. Now uses balance-before/after pattern.
    ///      OPC is not fee-on-transfer, so actualReceived == amount in practice; this is
    ///      defensive programming for future token compatibility.
    /// @param poolId The pool to deposit into
    /// @param amount The amount of tokens to deposit
    function deposit(bytes32 poolId, uint256 amount) external poolExists(poolId) {
        if (amount == 0) revert ZeroAmount();

        uint256 balanceBefore = IERC20(token).balanceOf(address(this));
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        uint256 actualReceived = IERC20(token).balanceOf(address(this)) - balanceBefore;
        _pools[poolId].balance += actualReceived;

        emit PoolDeposit(poolId, msg.sender, actualReceived);
    }

    /// @notice Withdraw tokens from a pool. Only the pool manager can withdraw.
    /// @param poolId The pool to withdraw from
    /// @param to The recipient address
    /// @param amount The amount of tokens to withdraw
    function withdraw(bytes32 poolId, address to, uint256 amount) external poolExists(poolId) {
        if (amount == 0) revert ZeroAmount();
        if (to == address(0)) revert ZeroAddress();

        Pool storage pool = _pools[poolId];
        if (msg.sender != pool.manager) revert NotPoolManager(poolId, msg.sender);
        if (amount > pool.balance) revert InsufficientPoolBalance(poolId, pool.balance, amount);

        pool.balance -= amount;
        IERC20(token).safeTransfer(to, amount);

        emit PoolWithdraw(poolId, to, amount);
    }

    /// @notice Update the manager of a pool — permanently disabled.
    /// @dev Red-team R2 RC1 / S2-F1 fix: ALL pool managers are now immutable
    ///      after initial registration. Previously only TREASURY_POOL_ID was
    ///      protected; non-treasury pools (including the ~150M OPC airdrop pool)
    ///      could have their managers rotated via a low-threshold governance
    ///      proposal, enabling a sybil-majority to drain any non-treasury pool.
    ///
    ///      Function signature preserved for interface compatibility but always
    ///      reverts. To change a pool manager, deploy a new FundIsolation via
    ///      the 72h UUPS upgrade path.
    /// @param poolId The pool (always reverts)
    /// @param newManager Ignored (always reverts)
    function updatePoolManager(bytes32 poolId, address newManager) external onlyGovernance poolExists(poolId) {
        revert PoolManagerImmutable(poolId);
    }

    // ============ Cross-Pool Transfer (Triple-Lock) ============

    /// @notice Propose a cross-pool transfer. Only multisig can propose.
    /// @param fromPool The source pool
    /// @param toPool The destination pool
    /// @param amount The amount to transfer
    /// @return proposalId The ID of the created proposal
    function proposeCrossPoolTransfer(
        bytes32 fromPool,
        bytes32 toPool,
        uint256 amount
    ) external onlyMultisig returns (uint256 proposalId) {
        if (amount == 0) revert ZeroAmount();
        if (!_pools[fromPool].exists) revert PoolNotFound(fromPool);
        if (!_pools[toPool].exists) revert PoolNotFound(toPool);
        if (amount > _pools[fromPool].balance) {
            revert InsufficientPoolBalance(fromPool, _pools[fromPool].balance, amount);
        }

        uint256 executeAfter = block.timestamp + timelock;
        uint256 expiresAt = executeAfter + EXECUTION_WINDOW;

        proposalId = _transfers.length;
        _transfers.push(
            CrossPoolTransfer({
                fromPool: fromPool,
                toPool: toPool,
                amount: amount,
                proposedAt: block.timestamp,
                executeAfter: executeAfter,
                expiresAt: expiresAt,
                status: TransferStatus.Pending,
                communityVotePassed: false
            })
        );

        emit CrossPoolTransferProposed(proposalId, fromPool, toPool, amount, executeAfter);
    }

    /// @notice Set the governance contract address. Only owner can call, ONE-TIME.
    /// @dev Red-team S3-F2 side-effect fix: one-shot guard prevents owner from
    ///      flipping governance back and forth to forge community votes via a
    ///      sham governance contract, then reverting. After M2 deployment the
    ///      value is immutable in practice.
    /// @param _governance The governance contract address
    function setGovernance(address _governance) external onlyOwner {
        if (_governance == address(0)) revert ZeroAddress();
        if (governance != address(0)) revert GovernanceAlreadySet();
        governance = _governance;
        emit GovernanceSet(_governance);
    }

    /// @notice Mark a cross-pool transfer proposal as having passed community vote.
    /// @dev Red-team S3-F2 (C4) fix: previously allowed `owner()` to mark votes,
    ///      making the third "community vote" lock of the triple-lock entirely
    ///      fictional (owner could rubber-stamp themselves). Now only the real
    ///      Governance contract can mark. Also requires status == Pending so a
    ///      cancelled or already-executed proposal cannot have its bool flipped
    ///      after the fact.
    /// @param proposalId The proposal to mark
    function markCommunityVotePassed(uint256 proposalId) external onlyGovernance {
        CrossPoolTransfer storage transfer_ = _transfers[proposalId];
        if (transfer_.status != TransferStatus.Pending) revert NotAuthorized();
        transfer_.communityVotePassed = true;
        emit CommunityVoteMarked(proposalId, msg.sender);
    }

    /// @notice Execute a cross-pool transfer after all three conditions are met.
    /// @dev Conditions: (1) timelock elapsed, (2) community vote passed, (3) within execution window
    ///      Red-team M8 / S3-F10 fix: previously permissionless — anyone could front-run a cancel
    ///      by calling execute first. Now restricted to onlyMultisig, matching the propose/cancel ACL.
    /// @param proposalId The proposal to execute
    function executeCrossPoolTransfer(uint256 proposalId) external onlyMultisig {
        CrossPoolTransfer storage transfer = _transfers[proposalId];

        if (transfer.status == TransferStatus.Executed) revert TransferAlreadyExecuted(proposalId);
        if (transfer.status == TransferStatus.Cancelled) revert TransferCancelled(proposalId);
        if (!transfer.communityVotePassed) revert CommunityVoteNotPassed(proposalId);
        if (block.timestamp < transfer.executeAfter) {
            revert TransferNotReady(transfer.executeAfter, block.timestamp);
        }
        if (block.timestamp > transfer.expiresAt) revert TransferExpired(transfer.expiresAt);

        // Bookkeeping only: move balance between pools (no token transfer)
        Pool storage fromPool = _pools[transfer.fromPool];
        Pool storage toPool = _pools[transfer.toPool];

        // Re-check balance at execution time
        if (transfer.amount > fromPool.balance) {
            revert InsufficientPoolBalance(transfer.fromPool, fromPool.balance, transfer.amount);
        }

        fromPool.balance -= transfer.amount;
        toPool.balance += transfer.amount;

        transfer.status = TransferStatus.Executed;

        emit CrossPoolTransferExecuted(proposalId);
    }

    /// @notice Cancel a pending cross-pool transfer proposal. Only multisig can cancel.
    /// @param proposalId The proposal to cancel
    function cancelCrossPoolTransfer(uint256 proposalId) external onlyMultisig {
        CrossPoolTransfer storage transfer = _transfers[proposalId];

        if (transfer.status == TransferStatus.Executed) revert TransferAlreadyExecuted(proposalId);
        if (transfer.status == TransferStatus.Cancelled) revert TransferCancelled(proposalId);

        transfer.status = TransferStatus.Cancelled;

        emit CrossPoolTransferCancelled(proposalId);
    }

    // ============ Timelock Management ============

    /// @notice Update the timelock duration. Must be >= MIN_TIMELOCK.
    /// @param newTimelock The new timelock duration in seconds
    function updateTimelock(uint256 newTimelock) external onlyOwner {
        if (newTimelock < MIN_TIMELOCK) revert TimelockTooShort(MIN_TIMELOCK);

        uint256 oldTimelock = timelock;
        timelock = newTimelock;

        emit TimelockUpdated(oldTimelock, newTimelock);
    }

    // ============ View Functions ============

    /// @notice Get pool details by ID
    /// @param poolId The pool identifier
    /// @return The pool struct
    function getPool(bytes32 poolId) external view returns (Pool memory) {
        return _pools[poolId];
    }

    /// @notice Get pool balance by ID
    /// @param poolId The pool identifier
    /// @return The pool balance
    function getPoolBalance(bytes32 poolId) external view returns (uint256) {
        return _pools[poolId].balance;
    }

    /// @notice Get a cross-pool transfer proposal by ID
    /// @param proposalId The proposal identifier
    /// @return The transfer struct
    function getTransfer(uint256 proposalId) external view returns (CrossPoolTransfer memory) {
        return _transfers[proposalId];
    }

    /// @notice Get the total number of cross-pool transfer proposals
    /// @return The number of proposals
    function transferCount() external view returns (uint256) {
        return _transfers.length;
    }

    // ============ UUPS upgrade timelock ============

    /// @notice Schedule a new implementation. Red-team C5 (S3-F3) fix.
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
