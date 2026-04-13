// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IFundIsolation - Fund Pool Isolation Interface
/// @notice 12 named pools with triple-condition cross-pool transfers
interface IFundIsolation {
    // ============ Events ============
    event PoolRegistered(bytes32 indexed poolId, string name, address manager);
    event PoolDeposit(bytes32 indexed poolId, address indexed from, uint256 amount);
    event PoolWithdraw(bytes32 indexed poolId, address indexed to, uint256 amount);
    event CrossPoolTransferProposed(
        uint256 indexed proposalId,
        bytes32 indexed fromPool,
        bytes32 indexed toPool,
        uint256 amount,
        uint256 executeAfter
    );
    event CrossPoolTransferExecuted(uint256 indexed proposalId);
    event CrossPoolTransferCancelled(uint256 indexed proposalId);
    event CommunityVoteMarked(uint256 indexed proposalId, address indexed marker);
    event TimelockUpdated(uint256 oldTimelock, uint256 newTimelock);
    event ManagerUpdated(bytes32 indexed poolId, address oldManager, address newManager);
    event FundIsolationInitialized(address token, address multisig, uint256 timelock);
    event GovernanceSet(address indexed governance);
    // UUPS upgrade timelock (red-team C2/C5)
    event UpgradeScheduled(address indexed newImpl, uint256 readyAt);
    event UpgradeCancelled(address indexed oldPendingImpl);

    // ============ Errors ============
    error PoolAlreadyExists(bytes32 poolId);
    error PoolNotFound(bytes32 poolId);
    error NotPoolManager(bytes32 poolId, address caller);
    error NotMultisig();
    error InsufficientPoolBalance(bytes32 poolId, uint256 available, uint256 required);
    error TransferNotReady(uint256 executeAfter, uint256 currentTime);
    error TransferExpired(uint256 expiry);
    error TransferAlreadyExecuted(uint256 proposalId);
    error TransferCancelled(uint256 proposalId);
    error ZeroAmount();
    error ZeroAddress();
    error NotAuthorized();
    error CommunityVoteNotPassed(uint256 proposalId);
    error TimelockTooShort(uint256 minimum);
    error GovernanceAlreadySet();
    // UUPS upgrade timelock (red-team C2/C5)
    error UpgradeNotScheduled();
    error UpgradeAlreadyScheduled();
    error UpgradeImplementationMismatch(address expected, address got);
    error UpgradeNotReady(uint256 readyAt, uint256 nowTs);
    // RH1: upgrade execution window — stale pending upgrades cannot be executed
    error UpgradeExpired();
    // Red-team H8 / S3-F8: Treasury pool manager is hard-coupled to Treasury forever
    error TreasuryPoolManagerImmutable();
    // Red-team R2 RC1 / S2-F1: ALL pool managers are immutable after registration
    error PoolManagerImmutable(bytes32 poolId);

    // ============ Enums ============
    enum TransferStatus {
        Pending,
        Executed,
        Cancelled,
        Expired
    }

    // ============ Structs ============
    struct Pool {
        string name;
        address manager;
        uint256 balance;
        bool exists;
    }

    struct CrossPoolTransfer {
        bytes32 fromPool;
        bytes32 toPool;
        uint256 amount;
        uint256 proposedAt;
        uint256 executeAfter;
        uint256 expiresAt;
        TransferStatus status;
        bool communityVotePassed;
    }

    // ============ Constants ============
    function MIN_TIMELOCK() external view returns (uint256);
    function EXECUTION_WINDOW() external view returns (uint256);

    // ============ State Queries ============
    function token() external view returns (address);
    function multisig() external view returns (address);
    function governance() external view returns (address);
    function timelock() external view returns (uint256);
    function getPool(bytes32 poolId) external view returns (Pool memory);
    function getPoolBalance(bytes32 poolId) external view returns (uint256);
    function getTransfer(uint256 proposalId) external view returns (CrossPoolTransfer memory);
    function transferCount() external view returns (uint256);

    // ============ Pool Management ============
    function registerPool(bytes32 poolId, string calldata name, address manager) external;
    function deposit(bytes32 poolId, uint256 amount) external;
    function withdraw(bytes32 poolId, address to, uint256 amount) external;
    function updatePoolManager(bytes32 poolId, address newManager) external;

    // ============ Cross-Pool Transfer ============
    function proposeCrossPoolTransfer(bytes32 fromPool, bytes32 toPool, uint256 amount) external returns (uint256 proposalId);
    function markCommunityVotePassed(uint256 proposalId) external;
    function executeCrossPoolTransfer(uint256 proposalId) external;
    function cancelCrossPoolTransfer(uint256 proposalId) external;
    function updateTimelock(uint256 newTimelock) external;
    function setGovernance(address _governance) external;

    // ============ UUPS ============
    function initialize(address _token, address _multisig, uint256 _timelock) external;
}
