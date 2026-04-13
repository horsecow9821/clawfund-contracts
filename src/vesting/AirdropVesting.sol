// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {IAirdropVesting} from "../interfaces/IAirdropVesting.sol";
import {IFundIsolation} from "../interfaces/IFundIsolation.sol";
import {Constants} from "../libraries/Constants.sol";

/// @title AirdropVesting - Activity-Bound Airdrop Vesting (UUPS Upgradeable)
/// @notice Manages 150M OPC airdrop with 3 tiers and progressive release:
///         20% instant, +30% after 3 votes, +50% after 30 active days.
///         Tokens are sent to user wallets on claim; transfer restrictions are enforced
///         via checkTransfer() called from OPCToken._update().
contract AirdropVesting is Initializable, UUPSUpgradeable, OwnableUpgradeable, IAirdropVesting {
    // ============ Constants ============
    uint256 public constant INSTANT_RATE = Constants.AIRDROP_INSTANT_RELEASE;
    uint256 public constant VOTING_RATE = Constants.AIRDROP_VOTING_RELEASE;
    uint256 public constant ACTIVE_RATE = Constants.AIRDROP_ACTIVE_RELEASE;
    uint256 public constant RATE_DENOMINATOR = Constants.BASIS_POINTS;
    uint256 public constant REQUIRED_VOTES = Constants.AIRDROP_REQUIRED_VOTES;
    uint256 public constant REQUIRED_ACTIVE_DAYS = Constants.AIRDROP_REQUIRED_ACTIVE_DAYS;

    bytes32 public constant AIRDROP_POOL_ID = keccak256("Growth_Airdrop");

    // ============ Storage ============
    address public token;
    address public voteOracle;
    address public freezeManager;
    address public fundIsolation;

    uint256 public totalAllocated;
    uint256 public totalRegistered;

    // ============ Mappings ============
    mapping(address => AirdropAllocation) private _allocations;
    TierInfo[3] private _tiers;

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

    // --- Merkle airdrop whitelist (red-team H3 / S2-F1 fix) ---
    /// @notice Merkle root of eligible airdrop recipients, set once by owner after
    ///         deployment. Each leaf is keccak256(abi.encodePacked(account, tier)).
    ///         Prevents permissionless claim drain (previously 13.6M OPC per tier).
    bytes32 public airdropMerkleRoot;
    /// @notice Per-address claim guard. An address may only claim once regardless of tier.
    mapping(address => bool) public hasClaimed;

    // --- Per-proposal vote dedup (red-team H4 / S2-F8 fix) ---
    /// @notice _voteRecorded[voter][proposalId] prevents voteOracle from bumping
    ///         the same voter's count multiple times for the same governance round.
    mapping(address => mapping(bytes32 => bool)) private _voteRecorded;

    // --- Freeze auto-expire (red-team M6 / S2-F9 fix) ---
    /// @notice Timestamp when each account was frozen. 0 = not frozen.
    ///         Auto-expires after MAX_FREEZE_DURATION. The AirdropAllocation.frozen
    ///         field is kept for backward compat (view return) but this mapping is
    ///         the authoritative check in checkTransfer / _isFrozen.
    mapping(address => uint256) private _freezeTimestamp;

    /// @notice Maximum duration a freeze can last before auto-expiring.
    uint256 public constant MAX_FREEZE_DURATION = 30 days;

    /// @notice R2 RC3: 48h delay for role setter changes
    uint256 public constant ROLE_CHANGE_DELAY = 48 hours;

    // R2 RC3: pending role changes
    address public pendingVoteOracle;
    uint256 public pendingVoteOracleReadyAt;
    address public pendingFreezeManager;
    uint256 public pendingFreezeManagerReadyAt;

    // ============ Upgrade gap ============
    // [50]->[48] pendingUpgradeImpl + pendingUpgradeReadyAt (C2/C5).
    // [48]->[45] airdropMerkleRoot + hasClaimed + _voteRecorded (H3/H4).
    // [45]->[44] _freezeTimestamp (M6).
    // [44]->[40] pendingVoteOracle + readyAt + pendingFreezeManager + readyAt (R2 RC3).
    uint256[40] private _gap;

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @notice Initialize the AirdropVesting contract
    /// @param _token The OPC token contract address
    /// @param _freezeManager The freeze manager address (anti-sybil)
    function initialize(address _token, address _freezeManager) external initializer {
        if (_token == address(0)) revert ZeroAddress();
        if (_freezeManager == address(0)) revert ZeroAddress();

        __Ownable_init(msg.sender);
        __UUPSUpgradeable_init();

        token = _token;
        freezeManager = _freezeManager;

        // Initialize tier info
        _tiers[0] = TierInfo({
            amountPerRecipient: Constants.AIRDROP_TIER_0_AMOUNT,
            maxRecipients: Constants.AIRDROP_TIER_0_CAPACITY,
            claimedCount: 0
        });
        _tiers[1] = TierInfo({
            amountPerRecipient: Constants.AIRDROP_TIER_1_AMOUNT,
            maxRecipients: Constants.AIRDROP_TIER_1_CAPACITY,
            claimedCount: 0
        });
        _tiers[2] = TierInfo({
            amountPerRecipient: Constants.AIRDROP_TIER_2_AMOUNT,
            maxRecipients: Constants.AIRDROP_TIER_2_CAPACITY,
            claimedCount: 0
        });
    }

    // ============ User Functions ============

    /// @notice Claim airdrop for a specific tier. Transfers tier amount to caller's wallet.
    /// @dev Red-team H3 / S2-F1 fix: caller must provide a merkle proof against
    ///      the owner-set airdropMerkleRoot. Each leaf is
    ///      keccak256(abi.encodePacked(account, tier)). Without this gate, any
    ///      fresh EOA could drain a full tier (13.6M OPC).
    /// @param tier The airdrop tier (0, 1, or 2)
    /// @param merkleProof Merkle proof for (msg.sender, tier) against airdropMerkleRoot
    function claimAirdrop(uint8 tier, bytes32[] calldata merkleProof) external {
        if (tier > 2) revert InvalidTier(tier);
        if (airdropMerkleRoot == bytes32(0)) revert MerkleRootNotSet();
        if (hasClaimed[msg.sender]) revert AlreadyAllocated(msg.sender);
        if (_allocations[msg.sender].totalAmount > 0) revert AlreadyAllocated(msg.sender);

        // Verify merkle proof. Leaf is double-hashed per OZ standard
        // (prevents second-preimage via leaf/node collision).
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(msg.sender, tier))));
        if (!MerkleProof.verify(merkleProof, airdropMerkleRoot, leaf)) revert InvalidMerkleProof();

        hasClaimed[msg.sender] = true;

        TierInfo storage tierInfo = _tiers[tier];
        if (tierInfo.claimedCount >= tierInfo.maxRecipients) revert TierSoldOut(tier);

        uint256 tierAmount = tierInfo.amountPerRecipient;
        uint256 instantAmount = tierAmount * INSTANT_RATE / RATE_DENOMINATOR;
        uint256 votingAmount = tierAmount * VOTING_RATE / RATE_DENOMINATOR;
        uint256 activeAmount = tierAmount - instantAmount - votingAmount;

        // Effects
        tierInfo.claimedCount += 1;
        totalAllocated += tierAmount;
        totalRegistered += 1;

        _allocations[msg.sender] = AirdropAllocation({
            totalAmount: tierAmount,
            instantAmount: instantAmount,
            votingAmount: votingAmount,
            activeAmount: activeAmount,
            released: instantAmount,
            claimed: 0,
            voteCount: 0,
            activeDayCount: 0,
            firstActivityTime: 0,
            lastActivityTime: 0,
            frozen: false,
            phase: ReleasePhase.Instant
        });

        // Interaction: withdraw from FundIsolation pool to user's wallet
        IFundIsolation(fundIsolation).withdraw(AIRDROP_POOL_ID, msg.sender, tierAmount);

        emit AirdropAllocated(msg.sender, tierAmount, instantAmount);
    }

    /// @notice Accounting-only withdraw. Updates claimed to match currently released amount.
    ///         No token transfer (tokens are already in user's wallet from claimAirdrop).
    /// @return amount The newly claimable amount (released - previously claimed)
    function withdraw() external returns (uint256 amount) {
        AirdropAllocation storage alloc = _allocations[msg.sender];
        if (alloc.totalAmount == 0) revert NotAllocated(msg.sender);

        uint256 released = _computeReleased(alloc);
        amount = released - alloc.claimed;
        if (amount == 0) revert NothingToClaim();

        alloc.released = released;
        alloc.claimed = released;

        emit TokensClaimed(msg.sender, amount);
    }

    // ============ Oracle Functions ============

    /// @notice Record a governance vote for an airdrop recipient. Only callable by voteOracle.
    /// @dev Red-team H4 / S2-F8 fix: requires a proposalId (or roundId) and
    ///      deduplicates (voter, proposalId) to prevent a malicious oracle
    ///      from bumping the same voter's count three times in a single block
    ///      to instantly unlock the voting-gated tranche (30%).
    /// @param voter The voter address
    /// @param proposalId The governance proposal / round id this vote belongs to
    function recordVote(address voter, bytes32 proposalId) external {
        if (msg.sender != voteOracle) revert NotAuthorizedOracle();

        if (_voteRecorded[voter][proposalId]) revert VoteAlreadyRecorded(voter, proposalId);

        AirdropAllocation storage alloc = _allocations[voter];
        if (alloc.totalAmount == 0) revert NotAllocated(voter);

        _voteRecorded[voter][proposalId] = true;
        alloc.voteCount += 1;

        emit VoteRecorded(voter, alloc.voteCount);

        // Check if voting milestone just reached
        if (alloc.voteCount == REQUIRED_VOTES) {
            _updatePhase(alloc, voter);
            emit VotingMilestoneReached(voter, alloc.voteCount, alloc.votingAmount);
        }
    }

    /// @notice Record an activity day for an airdrop recipient. Only callable by voteOracle.
    ///         Same-day activities are deduplicated using UTC day boundaries.
    /// @param user The user address
    function recordActivity(address user) external {
        if (msg.sender != voteOracle) revert NotAuthorizedOracle();

        AirdropAllocation storage alloc = _allocations[user];
        if (alloc.totalAmount == 0) revert NotAllocated(user);

        // Deduplicate: only count if different UTC day
        uint256 currentDay = block.timestamp / 1 days;
        uint256 lastDay = alloc.lastActivityTime / 1 days;

        if (alloc.lastActivityTime == 0 || currentDay != lastDay) {
            if (alloc.firstActivityTime == 0) {
                alloc.firstActivityTime = block.timestamp;
            }
            alloc.activeDayCount += 1;
            alloc.lastActivityTime = block.timestamp;

            emit ActivityRecorded(user, block.timestamp);

            // Check if activity milestone just reached
            if (alloc.activeDayCount == REQUIRED_ACTIVE_DAYS) {
                _updatePhase(alloc, user);
                emit ActiveMilestoneReached(user, alloc.activeDayCount, alloc.activeAmount);
            }
        }
    }

    // ============ Management Functions ============

    /// @notice Freeze an airdrop account. Frozen accounts cannot transfer any tokens.
    /// @dev Red-team M6 / S2-F9 fix: freeze now auto-expires after MAX_FREEZE_DURATION
    ///      (30 days). A compromised freezeManager can grief, but the damage is
    ///      time-bounded. Owner can re-freeze via governance proposal if truly sybil.
    /// @param account The account to freeze
    /// @param reason The reason for freezing (e.g. "sybil detected")
    function freezeAccount(address account, string calldata reason) external {
        if (msg.sender != freezeManager) revert NotAuthorizedFreezeManager();

        AirdropAllocation storage alloc = _allocations[account];
        if (alloc.totalAmount == 0) revert NotAllocated(account);

        alloc.frozen = true; // backward compat (struct field for view)
        _freezeTimestamp[account] = block.timestamp;

        emit TokensFrozen(account, alloc.totalAmount, reason);
    }

    /// @notice Unfreeze an airdrop account, restoring transfer ability.
    /// @param account The account to unfreeze
    function unfreezeAccount(address account) external {
        if (msg.sender != freezeManager) revert NotAuthorizedFreezeManager();

        AirdropAllocation storage alloc = _allocations[account];
        if (alloc.totalAmount == 0) revert NotAllocated(account);

        alloc.frozen = false; // backward compat
        _freezeTimestamp[account] = 0;
    }

    /// @dev Check if an account is currently frozen (authoritative check).
    ///      Auto-expires after MAX_FREEZE_DURATION from the freeze timestamp.
    function _isFrozen(address account) internal view returns (bool) {
        uint256 frozenAt = _freezeTimestamp[account];
        if (frozenAt == 0) return false;
        if (block.timestamp > frozenAt + MAX_FREEZE_DURATION) return false;
        return true;
    }

    /// @notice Set the airdrop merkle root. Owner only, ONE-TIME operation.
    /// @dev Red-team H3 / S2-F1 fix: merkle root is set once after deployment
    ///      (and generally after the off-chain eligibility script runs). A
    ///      bytes32(0) root blocks all claims, which is the intended initial
    ///      state immediately post-deploy. Once set, it cannot be changed —
    ///      any change would require a governance-authorized upgrade that
    ///      replaces the storage layout.
    /// @param root The merkle root over leaves keccak256(keccak256(abi.encode(account, tier)))
    function setAirdropMerkleRoot(bytes32 root) external onlyOwner {
        if (airdropMerkleRoot != bytes32(0)) revert MerkleRootAlreadySet();
        if (root == bytes32(0)) revert MerkleRootNotSet();
        airdropMerkleRoot = root;
        emit AirdropMerkleRootSet(root);
    }

    /// @notice First-time vote oracle initialization (deploy flow only).
    /// @param _oracle The oracle address
    function initVoteOracle(address _oracle) external onlyOwner {
        if (voteOracle != address(0)) revert AlreadyInitialized();
        if (_oracle == address(0)) revert ZeroAddress();
        voteOracle = _oracle;
        emit OracleUpdated(address(0), _oracle);
    }

    function scheduleVoteOracleChange(address newOracle) external onlyOwner {
        if (newOracle == address(0)) revert ZeroAddress();
        pendingVoteOracle = newOracle;
        pendingVoteOracleReadyAt = block.timestamp + ROLE_CHANGE_DELAY;
        emit VoteOracleChangeScheduled(newOracle, pendingVoteOracleReadyAt);
    }

    function executeVoteOracleChange() external onlyOwner {
        if (pendingVoteOracle == address(0)) revert RoleChangeNotScheduled();
        if (block.timestamp < pendingVoteOracleReadyAt) revert RoleChangeNotReady(pendingVoteOracleReadyAt);
        if (block.timestamp > pendingVoteOracleReadyAt + ROLE_CHANGE_DELAY) revert RoleChangeExpired();
        address old = voteOracle;
        voteOracle = pendingVoteOracle;
        delete pendingVoteOracle;
        delete pendingVoteOracleReadyAt;
        emit OracleUpdated(old, voteOracle);
    }

    function cancelVoteOracleChange() external onlyOwner {
        address pending = pendingVoteOracle;
        if (pending == address(0)) revert RoleChangeNotScheduled();
        delete pendingVoteOracle;
        delete pendingVoteOracleReadyAt;
        emit VoteOracleChangeCancelled(pending);
    }

    /// @notice First-time freeze manager initialization (deploy flow only).
    /// @param _manager The freeze manager address
    function initFreezeManager(address _manager) external onlyOwner {
        if (freezeManager != address(0)) revert AlreadyInitialized();
        if (_manager == address(0)) revert ZeroAddress();
        freezeManager = _manager;
        emit FreezeManagerUpdated(address(0), _manager);
    }

    function scheduleFreezeManagerChange(address newManager) external onlyOwner {
        if (newManager == address(0)) revert ZeroAddress();
        pendingFreezeManager = newManager;
        pendingFreezeManagerReadyAt = block.timestamp + ROLE_CHANGE_DELAY;
        emit FreezeManagerChangeScheduled(newManager, pendingFreezeManagerReadyAt);
    }

    function executeFreezeManagerChange() external onlyOwner {
        if (pendingFreezeManager == address(0)) revert RoleChangeNotScheduled();
        if (block.timestamp < pendingFreezeManagerReadyAt) revert RoleChangeNotReady(pendingFreezeManagerReadyAt);
        if (block.timestamp > pendingFreezeManagerReadyAt + ROLE_CHANGE_DELAY) revert RoleChangeExpired();
        address old = freezeManager;
        freezeManager = pendingFreezeManager;
        delete pendingFreezeManager;
        delete pendingFreezeManagerReadyAt;
        emit FreezeManagerUpdated(old, freezeManager);
    }

    function cancelFreezeManagerChange() external onlyOwner {
        address pending = pendingFreezeManager;
        if (pending == address(0)) revert RoleChangeNotScheduled();
        delete pendingFreezeManager;
        delete pendingFreezeManagerReadyAt;
        emit FreezeManagerChangeCancelled(pending);
    }

    /// @notice Set the FundIsolation contract address. Owner only, one-time setter.
    /// @dev Red-team M5 / S2-F4 fix: post-deploy rug risk — owner could redirect
    ///      claimAirdrop to a malicious FundIsolation that silently no-ops the withdraw.
    ///      Now reverts if already set. Re-pointing requires a UUPS upgrade.
    /// @param _fundIsolation The FundIsolation contract address
    function setFundIsolation(address _fundIsolation) external onlyOwner {
        if (_fundIsolation == address(0)) revert ZeroAddress();
        if (fundIsolation != address(0)) revert FundIsolationAlreadySet();

        fundIsolation = _fundIsolation;
        emit FundIsolationSet(_fundIsolation);
    }

    // ============ Transfer Hook ============

    /// @notice Called by OPCToken._update() on every transfer. Returns whether the transfer is allowed.
    /// @dev For non-airdrop users, always returns true. For airdrop users, restricts unreleased tokens.
    /// @param from The sender address
    /// @param amount The transfer amount
    /// @return True if the transfer is allowed
    function checkTransfer(address from, uint256 amount) external view returns (bool) {
        AirdropAllocation storage alloc = _allocations[from];

        // Non-airdrop user: no restrictions
        if (alloc.totalAmount == 0) return true;

        // Frozen account: all transfers blocked (uses _isFrozen for auto-expire, M6 fix)
        if (_isFrozen(from)) return false;

        // Compute live released amount from milestones
        uint256 released = _computeReleased(alloc);
        uint256 unreleased = alloc.totalAmount - released;

        // User's balance must cover both the transfer and the unreleased tokens
        uint256 balance = IERC20(token).balanceOf(from);
        if (balance < unreleased) return false;

        uint256 transferable = balance - unreleased;
        return amount <= transferable;
    }

    // ============ View Functions ============

    /// @notice Get the full allocation details for an account
    /// @param recipient The account to query
    /// @return alloc The AirdropAllocation struct (with live-computed released value)
    function getAllocation(address recipient) external view returns (AirdropAllocation memory alloc) {
        alloc = _allocations[recipient];
        if (alloc.totalAmount > 0) {
            alloc.released = _computeReleased(_allocations[recipient]);
        }
    }

    /// @notice Get tier information
    /// @param tier The tier index (0, 1, or 2)
    /// @return The TierInfo struct
    function getTierInfo(uint8 tier) external view returns (TierInfo memory) {
        if (tier > 2) revert InvalidTier(tier);
        return _tiers[tier];
    }

    /// @notice Get the claimable amount (released - claimed) for an account
    /// @param recipient The account to query
    /// @return The amount that can be claimed via withdraw()
    function claimableAmount(address recipient) external view returns (uint256) {
        AirdropAllocation storage alloc = _allocations[recipient];
        if (alloc.totalAmount == 0) return 0;

        uint256 released = _computeReleased(alloc);
        return released - alloc.claimed;
    }

    /// @notice Check if a transfer of the given amount is allowed for an account
    /// @param account The account to check
    /// @param amount The transfer amount
    /// @return True if the transfer would be allowed
    function isTransferable(address account, uint256 amount) external view returns (bool) {
        AirdropAllocation storage alloc = _allocations[account];

        if (alloc.totalAmount == 0) return true;
        if (_isFrozen(account)) return false;

        uint256 released = _computeReleased(alloc);
        uint256 unreleased = alloc.totalAmount - released;
        uint256 balance = IERC20(token).balanceOf(account);
        if (balance < unreleased) return false;

        uint256 transferable = balance - unreleased;
        return amount <= transferable;
    }

    // ============ Internal Functions ============

    /// @notice Compute the total released amount based on milestones (live calculation)
    /// @param alloc The allocation to compute for
    /// @return released The total released amount
    function _computeReleased(AirdropAllocation storage alloc) internal view returns (uint256 released) {
        // Instant release is always available
        released = alloc.instantAmount;

        // Voting gate: +30% after required votes
        if (alloc.voteCount >= REQUIRED_VOTES) {
            released += alloc.votingAmount;
        }

        // Activity gate: +50% after required active days
        if (alloc.activeDayCount >= REQUIRED_ACTIVE_DAYS) {
            released += alloc.activeAmount;
        }
    }

    /// @notice Update the release phase based on current milestones
    /// @param alloc The allocation to update
    /// @param account The account address (for event context, unused in logic)
    function _updatePhase(AirdropAllocation storage alloc, address account) internal {
        // Suppress unused parameter warning
        (account);

        bool votingPassed = alloc.voteCount >= REQUIRED_VOTES;
        bool activityPassed = alloc.activeDayCount >= REQUIRED_ACTIVE_DAYS;

        if (votingPassed && activityPassed) {
            alloc.phase = ReleasePhase.FullyVested;
        } else if (activityPassed) {
            alloc.phase = ReleasePhase.ActiveGate;
        } else if (votingPassed) {
            alloc.phase = ReleasePhase.VotingGate;
        }
    }

    // ============ UUPS upgrade timelock ============

    /// @notice Schedule a new implementation. Red-team S2-F2 (C2) fix.
    ///         Prevents single-tx drain of the 150M OPC airdrop pool via
    ///         malicious upgradeToAndCall by a compromised owner key.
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
