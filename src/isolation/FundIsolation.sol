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

    // --- Storage ---
    address public token;
    address public multisig;
    uint256 public timelock;
    mapping(bytes32 => Pool) private _pools;
    CrossPoolTransfer[] private _transfers;
    address public governance; // V2: consumes one gap slot

    // --- Gap for upgrades ---
    uint256[49] private _gap;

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
    /// @param poolId The pool to deposit into
    /// @param amount The amount of tokens to deposit
    function deposit(bytes32 poolId, uint256 amount) external poolExists(poolId) {
        if (amount == 0) revert ZeroAmount();

        _pools[poolId].balance += amount;
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);

        emit PoolDeposit(poolId, msg.sender, amount);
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

    /// @notice Update the manager of a pool
    /// @param poolId The pool to update
    /// @param newManager The new manager address
    function updatePoolManager(bytes32 poolId, address newManager) external onlyOwner poolExists(poolId) {
        if (newManager == address(0)) revert ZeroAddress();

        address oldManager = _pools[poolId].manager;
        _pools[poolId].manager = newManager;

        emit ManagerUpdated(poolId, oldManager, newManager);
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

    /// @notice Set the governance contract address. Only owner can call.
    /// @param _governance The governance contract address
    function setGovernance(address _governance) external onlyOwner {
        if (_governance == address(0)) revert ZeroAddress();
        governance = _governance;
        emit GovernanceSet(_governance);
    }

    /// @notice Mark a cross-pool transfer proposal as having passed community vote. Owner or governance.
    /// @param proposalId The proposal to mark
    function markCommunityVotePassed(uint256 proposalId) external {
        if (msg.sender != governance && msg.sender != owner()) revert NotAuthorized();
        _transfers[proposalId].communityVotePassed = true;
    }

    /// @notice Execute a cross-pool transfer after all three conditions are met.
    /// @dev Conditions: (1) timelock elapsed, (2) community vote passed, (3) within execution window
    /// @param proposalId The proposal to execute
    function executeCrossPoolTransfer(uint256 proposalId) external {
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

    // ============ UUPS ============

    /// @notice UUPS upgrade authorization
    /// @param newImplementation The new implementation address
    function _authorizeUpgrade(address newImplementation) internal override onlyOwner {}
}
