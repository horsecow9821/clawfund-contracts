// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IAirdropVesting - Activity-Bound Airdrop Vesting Interface
/// @notice 3-tier airdrop with 20% instant + 30% voting gate + 50% activity gate
interface IAirdropVesting {
    // ============ Events ============
    event AirdropAllocated(address indexed recipient, uint256 totalAmount, uint256 instantAmount);
    event VotingMilestoneReached(address indexed recipient, uint256 voteCount, uint256 releasedAmount);
    event ActiveMilestoneReached(address indexed recipient, uint256 activeDays, uint256 releasedAmount);
    event TokensClaimed(address indexed recipient, uint256 amount);
    event TokensFrozen(address indexed recipient, uint256 amount, string reason);
    event VoteRecorded(address indexed voter, uint256 newVoteCount);
    event ActivityRecorded(address indexed user, uint256 timestamp);
    event OracleUpdated(address indexed oldOracle, address indexed newOracle);
    event FreezeManagerUpdated(address indexed oldManager, address indexed newManager);
    // UUPS upgrade timelock (red-team C2/C5)
    event UpgradeScheduled(address indexed newImpl, uint256 readyAt);
    event UpgradeCancelled(address indexed oldPendingImpl);
    // Red-team H3 / S2-F1: merkle airdrop whitelist
    event AirdropMerkleRootSet(bytes32 indexed merkleRoot);
    // Red-team M5 / S2-F4: setFundIsolation one-time
    event FundIsolationSet(address indexed fundIsolation);

    // ============ Errors ============
    error AlreadyAllocated(address recipient);
    error NotAllocated(address recipient);
    error NothingToClaim();
    error TransferRestricted(address from, uint256 unreleasedAmount);
    error NotAuthorizedOracle();
    error NotAuthorizedFreezeManager();
    error TierSoldOut(uint8 tier);
    error InvalidTier(uint8 tier);
    error ZeroAddress();
    error AccountFrozen(address account);
    // UUPS upgrade timelock (red-team C2/C5)
    error UpgradeNotScheduled();
    error UpgradeAlreadyScheduled();
    error UpgradeImplementationMismatch(address expected, address got);
    error UpgradeNotReady(uint256 readyAt, uint256 nowTs);
    // RH1: upgrade execution window — stale pending upgrades cannot be executed
    error UpgradeExpired();
    // Red-team H3 / S2-F1: merkle airdrop whitelist
    error MerkleRootAlreadySet();
    error MerkleRootNotSet();
    error InvalidMerkleProof();
    // Red-team H4 / S2-F8: voteOracle per-proposal dedup
    error VoteAlreadyRecorded(address voter, bytes32 proposalId);
    // Red-team M5 / S2-F4: setFundIsolation one-time guard
    error FundIsolationAlreadySet();
    // Red-team R2 RC3: role setter timelock
    error RoleChangeNotScheduled();
    error RoleChangeNotReady(uint256 readyAt);
    error RoleChangeExpired();
    error AlreadyInitialized();
    // R2 RC3 events
    event VoteOracleChangeScheduled(address indexed newOracle, uint256 readyAt);
    event VoteOracleChangeCancelled(address indexed pendingOracle);
    event FreezeManagerChangeScheduled(address indexed newManager, uint256 readyAt);
    event FreezeManagerChangeCancelled(address indexed pendingManager);

    // ============ Enums ============
    enum ReleasePhase {
        Instant,
        VotingGate,
        ActiveGate,
        FullyVested
    }

    // ============ Structs ============
    struct AirdropAllocation {
        uint256 totalAmount;
        uint256 instantAmount;
        uint256 votingAmount;
        uint256 activeAmount;
        uint256 released;
        uint256 claimed;
        uint256 voteCount;
        uint256 activeDayCount;
        uint256 firstActivityTime;
        uint256 lastActivityTime;
        bool frozen;
        ReleasePhase phase;
    }

    struct TierInfo {
        uint256 amountPerRecipient;
        uint256 maxRecipients;
        uint256 claimedCount;
    }

    // ============ Constants ============
    function INSTANT_RATE() external view returns (uint256);
    function VOTING_RATE() external view returns (uint256);
    function ACTIVE_RATE() external view returns (uint256);
    function RATE_DENOMINATOR() external view returns (uint256);
    function REQUIRED_VOTES() external view returns (uint256);
    function REQUIRED_ACTIVE_DAYS() external view returns (uint256);

    // ============ State Queries ============
    function token() external view returns (address);
    function voteOracle() external view returns (address);
    function freezeManager() external view returns (address);
    function getAllocation(address recipient) external view returns (AirdropAllocation memory);
    function getTierInfo(uint8 tier) external view returns (TierInfo memory);
    function totalAllocated() external view returns (uint256);
    function totalRegistered() external view returns (uint256);
    function claimableAmount(address recipient) external view returns (uint256);
    function isTransferable(address account, uint256 amount) external view returns (bool);

    // ============ User Functions ============
    /// @dev Red-team H3 / S2-F1 fix: claims now require a merkle proof against
    ///      the owner-set merkle root. Each address may only claim once.
    function claimAirdrop(uint8 tier, bytes32[] calldata merkleProof) external;
    function withdraw() external returns (uint256 amount);

    // ============ Oracle Functions ============
    /// @dev Red-team H4 / S2-F8 fix: voter credit is tracked per-proposalId
    ///      to prevent a malicious oracle from bumping the same voter's count
    ///      without a real governance proposal.
    function recordVote(address voter, bytes32 proposalId) external;
    function recordActivity(address user) external;

    // ============ Management Functions ============
    function freezeAccount(address account, string calldata reason) external;
    function unfreezeAccount(address account) external;
    // R2 RC3: role setters replaced by schedule/execute timelock
    function initVoteOracle(address _oracle) external;
    function scheduleVoteOracleChange(address newOracle) external;
    function executeVoteOracleChange() external;
    function cancelVoteOracleChange() external;
    function initFreezeManager(address _manager) external;
    function scheduleFreezeManagerChange(address newManager) external;
    function executeFreezeManagerChange() external;
    function cancelFreezeManagerChange() external;

    // ============ Transfer Hook ============
    function checkTransfer(address from, uint256 amount) external view returns (bool);

    // ============ UUPS ============
    function initialize(address _token, address _freezeManager) external;
}
