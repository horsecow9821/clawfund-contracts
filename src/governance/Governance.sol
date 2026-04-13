// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {IGovernance} from "../interfaces/IGovernance.sol";
import {IAirdropVesting} from "../interfaces/IAirdropVesting.sol";
import {Constants} from "../libraries/Constants.sol";

/// @title Governance - Collective Intelligence Voting Platform (UUPS Upgradeable)
/// @notice Two-round commit-reveal voting for asset screening and action decisions,
///         plus general governance proposals. Emergency pause (3/5 maintainer multisig).
/// @dev Red-team S4-F2 fix: ERC-2771 trusted-forwarder support has been REMOVED.
///      Previously, Governance inherited ERC2771ContextUpgradeable and routed
///      OwnableUpgradeable._checkOwner through _msgSender(), which meant a
///      malicious/compromised trusted forwarder could append owner() to the
///      calldata and impersonate the owner on any onlyOwner admin path.
///      Because Option C (2026-04-08) chose Agent-pays-own-gas instead of a
///      sponsored Paymaster, ERC-2771 is no longer needed for M2. If Paymaster
///      support is re-introduced in the future, it MUST be refactored via
///      ERC-4337 or a separate relayer contract, NOT by re-adding ERC-2771 here.
contract Governance is
    Initializable,
    UUPSUpgradeable,
    OwnableUpgradeable,
    PausableUpgradeable,
    IGovernance
{
    // ============ Constants ============

    uint256 public constant REGISTRATION_COOLDOWN = Constants.REGISTRATION_COOLDOWN;
    uint256 public constant MIN_PARTICIPANTS = Constants.MIN_PARTICIPANTS;
    uint256 public constant QUORUM_BPS = Constants.QUORUM_BPS;
    uint256 public constant UPGRADE_QUORUM_BPS = Constants.UPGRADE_QUORUM_BPS;
    uint256 public constant SUPERMAJORITY_BPS = Constants.SUPERMAJORITY_BPS;
    // Bytecode optimization: internal constants (no getter needed; use Constants.sol directly)
    uint256 internal constant EXTENSION_PERIOD = Constants.EXTENSION_PERIOD;
    uint256 internal constant MAX_EXTENSIONS = Constants.MAX_EXTENSIONS;
    uint256 internal constant TOP_N = Constants.TOP_N;
    uint256 internal constant MAX_ASSET_NAME_LENGTH = Constants.MAX_ASSET_NAME_LENGTH;
    uint256 internal constant MAX_UNIQUE_ASSETS = Constants.MAX_UNIQUE_ASSETS;
    uint256 internal constant MAX_POSITION_BPS = Constants.MAX_POSITION_BPS;
    uint256 internal constant BASIS_POINTS = Constants.BASIS_POINTS;
    uint256 public constant PARAM_CHANGE_TIMELOCK = Constants.PARAM_CHANGE_TIMELOCK;
    uint256 public constant CONTRACT_UPGRADE_TIMELOCK = Constants.CONTRACT_UPGRADE_TIMELOCK;
    uint256 public constant CROSS_POOL_TRANSFER_TIMELOCK = Constants.CROSS_POOL_TRANSFER_TIMELOCK;
    uint256 public constant GENERAL_TIMELOCK = Constants.GENERAL_TIMELOCK;
    uint256 public constant DISCUSSION_PERIOD = Constants.DISCUSSION_PERIOD;
    uint256 public constant PROPOSAL_COMMIT_DURATION = Constants.PROPOSAL_COMMIT_DURATION;
    uint256 public constant PROPOSAL_REVEAL_DURATION = Constants.PROPOSAL_REVEAL_DURATION;

    /// @notice M10: Auto-lift pause after 72 hours if not explicitly unpaused
    uint256 public constant PAUSE_AUTO_LIFT_DURATION = 72 hours;

    /// @notice M11: Per-agent cooldown between proposals (7 days)
    uint256 public constant PROPOSAL_COOLDOWN = 7 days;

    /// @notice M11: Maximum active proposals per agent
    uint256 public constant MAX_ACTIVE_PROPOSALS_PER_AGENT = 3;

    /// @notice R2 RC2: 48h delay for admin setter changes (schedule → execute)
    uint256 public constant ADMIN_CHANGE_DELAY = 48 hours;

    // R2 RC2: precomputed selectors to save bytecode (used in validate + apply)
    bytes4 private constant _SEL_IGW = 0x0ef1adcd; // setIdentityGateway(address)
    bytes4 private constant _SEL_AV  = 0x1e392c6f; // setAirdropVesting(address)
    bytes4 private constant _SEL_FI  = 0xa59dda13; // setFundIsolation(address)
    bytes4 private constant _SEL_MS  = 0xf613e6be; // setMaintainerMultisig(address)

    // ============ Storage ============

    address public airdropVesting;
    address public fundIsolation;
    address public maintainerMultisig;
    address public identityGateway;

    uint256 private _registeredCount;
    uint256 private _votingCount;

    // ============ Mappings ============

    mapping(address => AgentInfo) private _agents;

    // ============ Voting Rounds Storage ============

    /// @dev Voting rounds indexed by roundId
    mapping(bytes32 => VotingRound) private _rounds;

    // Screening (Round 1)
    mapping(bytes32 => mapping(address => bytes32)) private _screeningCommits;
    mapping(bytes32 => mapping(address => bool)) private _screeningRevealed;
    mapping(bytes32 => mapping(bytes32 => uint256)) private _screeningVoteCounts;
    mapping(bytes32 => string[]) private _allAssets;
    mapping(bytes32 => mapping(bytes32 => bool)) private _assetExists;
    mapping(bytes32 => uint256) private _uniqueAssetCount;

    // Participation tracking
    mapping(bytes32 => mapping(address => bool)) private _hasParticipated;

    // Top N assets from tally
    mapping(bytes32 => string[]) private _topAssets;
    mapping(bytes32 => mapping(bytes32 => bool)) private _isTopAsset;

    // Action (Round 2) - per asset
    mapping(bytes32 => mapping(address => mapping(bytes32 => bytes32))) private _actionCommits;
    mapping(bytes32 => mapping(address => mapping(bytes32 => bool))) private _actionRevealed;

    // Action vote results
    mapping(bytes32 => mapping(bytes32 => uint256[5])) private _actionVoteCounts;
    mapping(bytes32 => mapping(bytes32 => uint256)) private _positionBpsSum;
    mapping(bytes32 => mapping(bytes32 => uint256)) private _positionBpsCount;

    // Vote credit tracking
    mapping(bytes32 => mapping(address => bool)) private _creditClaimed;

    // Active round tracking (for pause compensation in Task 10)
    bytes32[] private _activeRoundIds;

    // ============ Proposal Storage ============

    mapping(uint256 => Proposal) private _proposals;
    uint256 private _proposalCount;
    mapping(uint256 => mapping(address => bytes32)) private _proposalCommits;
    mapping(uint256 => mapping(address => bool)) private _proposalRevealed;

    // Target whitelist
    mapping(address => bool) private _proposalTargetWhitelist;

    // Active proposal tracking (for pause compensation in Task 10)
    uint256[] private _activeProposalIds;

    // Pause timestamp for timeline compensation
    uint256 private _pauseStartedAt;

    // Pending upgrade target (set by executeProposal, consumed by _authorizeUpgrade)
    address private _pendingUpgradeTarget;

    // M11: Per-agent proposal rate limiting
    mapping(address => uint256) private _lastProposalTime;
    mapping(address => uint256) private _activeProposalCount;

    /// @notice R2 RC2: generic admin change schedule. Key = keccak256(selector, newAddress).
    mapping(bytes32 => uint256) private _adminSchedule;

    // ============ Storage Gap ============
    // [19] -> [18] for _adminSchedule (R2 RC2)
    uint256[18] private __gap;

    // ============ Constructor ============

    /// @custom:oz-upgrades-unsafe-allow constructor
    /// @dev Red-team S4-F2 fix: removed trustedForwarder constructor param. Governance
    ///      no longer participates in ERC-2771 meta-tx forwarding.
    constructor() {
        _disableInitializers();
    }

    // ============ Initializer ============

    /// @notice Initialize the Governance contract
    /// @dev Red-team H11 / S4-F4 fix: identityGateway cannot be a required init
    ///      parameter because IdentityGateway.governance is immutable and set
    ///      in its own constructor, creating a circular deployment dependency.
    ///      Instead, the H11 defense-in-depth is applied in registerAgent
    ///      itself: when identityGateway is still unset, only owner() can
    ///      register agents (the old code relied on ERC-2771 being unable to
    ///      spoof address(0) as sender; post-C7 removal of ERC-2771 that was
    ///      already true, but an explicit gate is clearer).
    ///      Red-team H15 / S5-F7 fix: burnManager and treasury are added to
    ///      the initial proposal target whitelist so governance can call
    ///      updateThresholds / treasury functions via proposals.
    /// @param _owner Contract owner address
    /// @param _airdropVesting AirdropVesting contract address (for recordVote callback)
    /// @param _fundIsolation FundIsolation contract address (for markCommunityVotePassed)
    /// @param _maintainerMultisig Maintainer multisig address (for emergency pause)
    /// @param _burnManager BurnManager address — added to initial whitelist (H15 fix)
    /// @param _treasury Treasury address — added to initial whitelist (H15 fix)
    function initialize(
        address _owner,
        address _airdropVesting,
        address _fundIsolation,
        address _maintainerMultisig,
        address _burnManager,
        address _treasury
    ) external initializer {
        if (_owner == address(0)) revert ZeroAddress();
        if (_airdropVesting == address(0)) revert ZeroAddress();
        if (_fundIsolation == address(0)) revert ZeroAddress();
        if (_maintainerMultisig == address(0)) revert ZeroAddress();
        if (_burnManager == address(0)) revert ZeroAddress();
        if (_treasury == address(0)) revert ZeroAddress();

        __Ownable_init(_owner);
        __UUPSUpgradeable_init();
        __Pausable_init();

        airdropVesting = _airdropVesting;
        fundIsolation = _fundIsolation;
        maintainerMultisig = _maintainerMultisig;

        // Initialize proposal target whitelist with M1/M2 contract addresses + self.
        // Red-team H15: BurnManager + Treasury added so governance can invoke
        //                BurnManager.updateThresholds and Treasury management
        //                via formal proposals (previously those targets were
        //                not whitelisted, which deadlocked governance).
        _proposalTargetWhitelist[address(this)] = true;
        _proposalTargetWhitelist[_airdropVesting] = true;
        _proposalTargetWhitelist[_fundIsolation] = true;
        _proposalTargetWhitelist[_burnManager] = true;
        _proposalTargetWhitelist[_treasury] = true;
    }

    // ============ Agent Management (External) ============

    /// @notice Register an Agent (requires identity verification)
    /// @param agent Agent address to register
    /// @dev Only owner or identityGateway can call. After registration, agent must
    ///      wait REGISTRATION_COOLDOWN before enabling voting.
    ///      Red-team H11 / S4-F4 defense-in-depth: during the deploy window
    ///      before `setIdentityGateway` is called, identityGateway == 0.
    ///      Explicitly require sender == owner in that window rather than
    ///      relying on the implicit invariant that msg.sender can never be 0
    ///      (which was only guaranteed after C7 removed ERC-2771).
    function registerAgent(address agent) external {
        if (agent == address(0)) revert ZeroAddress();

        address sender = _msgSender();
        address gateway = identityGateway;
        if (gateway == address(0)) {
            if (sender != owner()) revert NotOwnerOrGateway();
        } else {
            if (sender != owner() && sender != gateway) revert NotOwnerOrGateway();
        }

        AgentInfo storage info = _agents[agent];
        if (info.registered) revert AlreadyRegistered();

        info.registered = true;
        info.votingEnabled = false;
        info.registeredAt = block.timestamp;
        info.totalVotes = 0;

        unchecked {
            ++_registeredCount;
        }

        emit AgentRegistered(agent);
    }

    /// @notice Enable voting for the calling Agent (Opt-in)
    /// @dev Agent calls this themselves after REGISTRATION_COOLDOWN has elapsed.
    ///      Reverts if already enabled (reuses VotingNotEnabled error to indicate
    ///      "voting state cannot be changed in this direction").
    function enableVoting() external {
        address sender = _msgSender();
        AgentInfo storage info = _agents[sender];

        if (!info.registered) revert NotRegistered();
        if (info.votingEnabled) revert VotingNotEnabled();

        uint256 readyAt = info.registeredAt + REGISTRATION_COOLDOWN;
        if (block.timestamp < readyAt) {
            revert CooldownNotElapsed(readyAt);
        }

        info.votingEnabled = true;

        unchecked {
            ++_votingCount;
        }

        emit AgentVotingEnabled(sender);
    }

    /// @notice Disable voting for the calling Agent (Opt-out)
    function disableVoting() external {
        address sender = _msgSender();
        AgentInfo storage info = _agents[sender];

        if (!info.registered) revert NotRegistered();
        if (!info.votingEnabled) revert VotingNotEnabled();

        info.votingEnabled = false;

        unchecked {
            --_votingCount;
        }

        emit AgentVotingDisabled(sender);
    }

    /// @notice Deactivate a registered Agent (owner or the agent itself)
    /// @param agent Agent address to deactivate
    /// @dev RH2 fix: _registeredCount only ever went up; now owner or the agent
    ///      can mark it as not registered and decrement both counters.
    function deactivateAgent(address agent) external {
        if (msg.sender != owner() && msg.sender != agent) revert NotAuthorized();
        AgentInfo storage info = _agents[agent];
        if (!info.registered) revert NotRegistered();

        info.registered = false;
        if (info.votingEnabled) {
            info.votingEnabled = false;
            unchecked { --_votingCount; }
        }
        unchecked { --_registeredCount; }

        emit AgentDeactivated(agent);
    }

    // ============ Agent View Functions (External) ============

    /// @notice Check if an Agent is registered
    /// @param agent Agent address to query
    /// @return True if the agent is registered
    function isRegistered(address agent) external view returns (bool) {
        return _agents[agent].registered;
    }

    /// @notice Check if an Agent has voting enabled
    /// @param agent Agent address to query
    /// @return True if the agent has voting enabled
    function isVotingEnabled(address agent) external view returns (bool) {
        return _agents[agent].votingEnabled;
    }

    /// @notice Get full Agent information
    /// @param agent Agent address to query
    /// @return AgentInfo struct with all fields
    function getAgentInfo(address agent) external view returns (AgentInfo memory) {
        return _agents[agent];
    }

    /// @notice Get total number of registered Agents
    /// @return Total registered agent count
    function totalRegisteredAgents() external view returns (uint256) {
        return _registeredCount;
    }

    /// @notice Get total number of Agents with voting enabled
    /// @return Total voting-enabled agent count
    function totalVotingAgents() external view returns (uint256) {
        return _votingCount;
    }

    // ============ Admin Setters — 48h Timelock (R2 RC2 fix) ============
    //
    // Red-team R2 RC2 / S3-F1: all 4 admin setters were instant, enabling
    // silent protocol takeover via a compromised owner key. Now they follow
    // a generic schedule → 48h wait → execute pattern. First-time init of
    // identityGateway is still instant (deploy-time circular dependency).

    /// @notice First-time identity gateway initialization (deploy flow only).
    /// @param _gateway The IdentityGateway address
    function initIdentityGateway(address _gateway) external onlyOwner {
        if (identityGateway != address(0)) revert AlreadyInitialized();
        if (_gateway == address(0)) revert ZeroAddress();
        identityGateway = _gateway;
        emit AdminChangeExecuted(this.initIdentityGateway.selector, address(0), _gateway);
    }

    /// @notice Schedule an admin address change. Must wait ADMIN_CHANGE_DELAY before executing.
    /// @param selector The setter selector (e.g., this.setIdentityGateway.selector)
    /// @param newAddress The new admin address
    function scheduleAdminChange(bytes4 selector, address newAddress) external onlyOwner {
        if (newAddress == address(0)) revert ZeroAddress();
        _validateAdminSelector(selector);
        bytes32 key = keccak256(abi.encodePacked(selector, newAddress));
        _adminSchedule[key] = block.timestamp + ADMIN_CHANGE_DELAY;
        emit AdminChangeScheduled(selector, newAddress, block.timestamp + ADMIN_CHANGE_DELAY);
    }

    /// @notice Execute a previously scheduled admin address change.
    /// @param selector The setter selector
    /// @param newAddress The new admin address (must match scheduled)
    function executeAdminChange(bytes4 selector, address newAddress) external onlyOwner {
        bytes32 key = keccak256(abi.encodePacked(selector, newAddress));
        uint256 readyAt = _adminSchedule[key];
        if (readyAt == 0) revert NoPendingAdminChange();
        if (block.timestamp < readyAt) revert AdminChangeNotReady(readyAt);
        if (block.timestamp > readyAt + ADMIN_CHANGE_DELAY) revert AdminChangeExpired();
        delete _adminSchedule[key];

        _applyAdminChange(selector, newAddress);
    }

    /// @notice Cancel a previously scheduled admin address change.
    /// @param selector The setter selector
    /// @param newAddress The scheduled address to cancel
    function cancelAdminChange(bytes4 selector, address newAddress) external onlyOwner {
        bytes32 key = keccak256(abi.encodePacked(selector, newAddress));
        if (_adminSchedule[key] == 0) revert NoPendingAdminChange();
        delete _adminSchedule[key];
        emit AdminChangeCancelled(selector, newAddress);
    }

    /// @dev Validate that the selector is one of the 4 allowed admin setters.
    function _validateAdminSelector(bytes4 s) internal pure {
        if (s != _SEL_IGW && s != _SEL_AV && s != _SEL_FI && s != _SEL_MS) {
            revert InvalidSelector();
        }
    }

    /// @dev Apply the admin change based on selector. Handles whitelist sync.
    function _applyAdminChange(bytes4 s, address n) internal {
        address old;
        if (s == _SEL_IGW) {
            old = identityGateway;
            identityGateway = n;
        } else if (s == _SEL_AV) {
            old = airdropVesting;
            if (old != address(0)) _proposalTargetWhitelist[old] = false;
            _proposalTargetWhitelist[n] = true;
            airdropVesting = n;
        } else if (s == _SEL_FI) {
            old = fundIsolation;
            if (old != address(0)) _proposalTargetWhitelist[old] = false;
            _proposalTargetWhitelist[n] = true;
            fundIsolation = n;
        } else {
            old = maintainerMultisig;
            maintainerMultisig = n;
        }
        emit AdminChangeExecuted(s, old, n);
    }

    // ============ Voting Round Management (External) ============

    /// @notice Create a new voting round
    /// @param roundId Unique round identifier
    /// @param assetClass Asset class ("crypto", "us_stock", "a_stock", "futures")
    /// @param screeningStart Screening commit phase start timestamp
    /// @param screeningDuration Duration of the screening commit phase
    /// @param revealDuration Duration of each reveal phase
    /// @param actionDuration Duration of the action commit phase
    function createRound(
        bytes32 roundId,
        string calldata assetClass,
        uint256 screeningStart,
        uint256 screeningDuration,
        uint256 revealDuration,
        uint256 actionDuration
    ) external onlyOwner {
        if (_rounds[roundId].screeningStart != 0) {
            revert RoundAlreadyExists(roundId);
        }
        if (!_isValidAssetClass(assetClass)) {
            revert InvalidAssetClass();
        }

        uint256 screeningEnd = screeningStart + screeningDuration;
        uint256 screeningRevealEnd = screeningEnd + revealDuration;
        uint256 actionStart = screeningRevealEnd;
        uint256 actionEnd = actionStart + actionDuration;
        uint256 actionRevealEnd = actionEnd + revealDuration;

        VotingRound storage round = _rounds[roundId];
        round.roundId = roundId;
        round.assetClass = assetClass;
        round.screeningStart = screeningStart;
        round.screeningEnd = screeningEnd;
        round.screeningRevealEnd = screeningRevealEnd;
        round.actionStart = actionStart;
        round.actionEnd = actionEnd;
        round.actionRevealEnd = actionRevealEnd;
        round.participantCount = 0;
        round.status = (block.timestamp >= screeningStart) ? RoundStatus.Committing : RoundStatus.NotStarted;
        round.extensionCount = 0;
        round.pausedDuration = 0;

        _activeRoundIds.push(roundId);

        emit RoundCreated(roundId, assetClass, screeningStart);
    }

    // ============ Screening Commit-Reveal (External) ============

    /// @notice Submit encrypted screening vote (commit)
    /// @param roundId Round identifier
    /// @param commitHash keccak256(abi.encodePacked(msg.sender, asset, salt))
    /// @dev Red-team H9 / S4-F1 fix: voter address is now included in the
    ///      commit hash to prevent copycat-commit sybil amplification.
    function commitScreening(bytes32 roundId, bytes32 commitHash) external whenNotPaused {
        address sender = _msgSender();
        AgentInfo storage info = _agents[sender];

        if (!info.registered) revert NotRegistered();
        if (!info.votingEnabled) revert VotingNotEnabled();

        VotingRound storage round = _rounds[roundId];
        if (block.timestamp < round.screeningStart || block.timestamp >= round.screeningEnd) {
            revert RoundNotInCommitPhase();
        }

        if (_screeningCommits[roundId][sender] != bytes32(0)) {
            revert AlreadyCommitted();
        }

        _screeningCommits[roundId][sender] = commitHash;

        emit ScreeningCommitted(roundId, sender, commitHash);
    }

    /// @notice Reveal screening vote
    /// @param roundId Round identifier
    /// @param asset The asset name submitted during commit
    /// @param salt The salt used to generate the commit hash
    function revealScreening(bytes32 roundId, string calldata asset, bytes32 salt) external whenNotPaused {
        address sender = _msgSender();
        AgentInfo storage info = _agents[sender];

        if (!info.registered) revert NotRegistered();

        VotingRound storage round = _rounds[roundId];
        if (block.timestamp < round.screeningEnd || block.timestamp >= round.screeningRevealEnd) {
            revert RoundNotInRevealPhase();
        }

        if (_screeningRevealed[roundId][sender]) {
            revert AlreadyRevealed();
        }

        // Verify commit hash — red-team H9 fix: binds commit to sender
        bytes32 computedHash = keccak256(abi.encodePacked(sender, asset, salt));
        if (computedHash != _screeningCommits[roundId][sender]) {
            revert CommitHashMismatch();
        }

        // Validate asset name length
        uint256 assetLen = bytes(asset).length;
        if (assetLen > MAX_ASSET_NAME_LENGTH) {
            revert AssetNameTooLong(assetLen, MAX_ASSET_NAME_LENGTH);
        }

        // Track unique assets
        bytes32 assetHash = keccak256(bytes(asset));
        if (!_assetExists[roundId][assetHash]) {
            if (_uniqueAssetCount[roundId] >= MAX_UNIQUE_ASSETS) {
                revert TooManyUniqueAssets(_uniqueAssetCount[roundId], MAX_UNIQUE_ASSETS);
            }
            _assetExists[roundId][assetHash] = true;
            _allAssets[roundId].push(asset);
            unchecked {
                ++_uniqueAssetCount[roundId];
            }
        }

        // Record vote
        _screeningRevealed[roundId][sender] = true;
        unchecked {
            ++_screeningVoteCounts[roundId][assetHash];
        }

        // Track participation
        if (!_hasParticipated[roundId][sender]) {
            _hasParticipated[roundId][sender] = true;
            unchecked {
                ++round.participantCount;
            }
        }

        emit ScreeningRevealed(roundId, sender, asset);
    }

    /// @notice Tally screening results — compute Top N assets by vote count
    /// @param roundId Round identifier
    /// @dev Must be called after screening reveal ends. Stores top N in _topAssets.
    function tallyScreening(bytes32 roundId) external {
        _tallyScreening(roundId);
    }

    /// @notice Submit encrypted action vote (commit, single asset)
    /// @param roundId Round identifier
    /// @param assetHash keccak256(bytes(asset)) — asset identifier
    /// @param commitHash keccak256(abi.encodePacked(msg.sender, asset, choice, positionBps, salt))
    /// @dev Red-team H9 / S4-F1 fix: voter address included in the commit
    ///      hash to prevent copycat-commit sybil amplification.
    function commitAction(bytes32 roundId, bytes32 assetHash, bytes32 commitHash) external whenNotPaused {
        _commitAction(roundId, assetHash, commitHash, _msgSender());
    }

    /// @notice Reveal action vote (single asset)
    /// @param roundId Round identifier
    /// @param asset Asset name (must be in Top N)
    /// @param choice Action choice
    /// @param positionBps Suggested position in basis points
    /// @param salt Random salt used during commit
    function revealAction(
        bytes32 roundId,
        string calldata asset,
        ActionChoice choice,
        uint256 positionBps,
        bytes32 salt
    ) external whenNotPaused {
        _revealAction(roundId, asset, choice, positionBps, salt, _msgSender());
    }

    /// @notice Batch commit action votes for multiple assets
    /// @param roundId Round identifier
    /// @param assetHashes Array of asset hashes
    /// @param commitHashes Array of corresponding commit hashes
    function commitActionBatch(
        bytes32 roundId,
        bytes32[] calldata assetHashes,
        bytes32[] calldata commitHashes
    ) external whenNotPaused {
        if (assetHashes.length != commitHashes.length) revert ArrayLengthMismatch();

        address sender = _msgSender();
        for (uint256 i = 0; i < assetHashes.length;) {
            _commitAction(roundId, assetHashes[i], commitHashes[i], sender);
            unchecked { ++i; }
        }
    }

    /// @notice Batch reveal action votes for multiple assets
    /// @param roundId Round identifier
    /// @param assets Array of asset names
    /// @param choices Array of action choices
    /// @param positionBps Array of position BPS values
    /// @param salts Array of salts
    function revealActionBatch(
        bytes32 roundId,
        string[] calldata assets,
        ActionChoice[] calldata choices,
        uint256[] calldata positionBps,
        bytes32[] calldata salts
    ) external whenNotPaused {
        uint256 len = assets.length;
        if (len != choices.length || len != positionBps.length || len != salts.length) {
            revert ArrayLengthMismatch();
        }

        address sender = _msgSender();
        for (uint256 i = 0; i < len;) {
            _revealAction(roundId, assets[i], choices[i], positionBps[i], salts[i], sender);
            unchecked { ++i; }
        }
    }

    /// @notice Finalize a voting round — checks participant threshold, extends or downgrades if insufficient
    /// @param roundId Round identifier
    function finalizeRound(bytes32 roundId) external whenNotPaused {
        VotingRound storage round = _rounds[roundId];

        // Must be past action reveal end
        if (block.timestamp < round.actionRevealEnd) {
            revert RoundNotEnded();
        }

        // Must not already be finalized or downgraded
        if (round.status == RoundStatus.Finalized || round.status == RoundStatus.Downgraded) {
            revert RoundAlreadyFinalized();
        }

        uint256 participants = round.participantCount;

        if (participants >= MIN_PARTICIPANTS) {
            // Enough participants — finalize
            round.status = RoundStatus.Finalized;
            _removeActiveRound(roundId);
            emit RoundFinalized(roundId, participants);
        } else if (round.extensionCount < MAX_EXTENSIONS) {
            // Not enough participants, but can extend
            unchecked {
                ++round.extensionCount;
            }
            round.screeningEnd += EXTENSION_PERIOD;
            round.screeningRevealEnd += EXTENSION_PERIOD;
            round.actionStart += EXTENSION_PERIOD;
            round.actionEnd += EXTENSION_PERIOD;
            round.actionRevealEnd += EXTENSION_PERIOD;
            round.status = RoundStatus.Extended;
            emit RoundExtended(roundId, round.actionRevealEnd, round.extensionCount);
        } else {
            // Max extensions reached — downgrade
            round.status = RoundStatus.Downgraded;
            _removeActiveRound(roundId);
            emit RoundDowngraded(roundId, participants);
        }
    }

    /// @notice Claim vote credit after round finalization (pull model)
    /// @param roundId Round identifier
    /// @dev Allowed during pause (no whenNotPaused modifier)
    function claimVoteCredit(bytes32 roundId) external {
        address caller = _msgSender();

        VotingRound storage round = _rounds[roundId];

        // Round must be Finalized or Downgraded
        if (round.status != RoundStatus.Finalized && round.status != RoundStatus.Downgraded) {
            revert RoundNotFinalized();
        }

        // Caller must have participated
        if (!_hasParticipated[roundId][caller]) {
            revert NotParticipant();
        }

        // Must not have already claimed
        if (_creditClaimed[roundId][caller]) {
            revert VoteCreditAlreadyClaimed();
        }

        // Mark claimed
        _creditClaimed[roundId][caller] = true;

        // Increment totalVotes
        unchecked {
            ++_agents[caller].totalVotes;
        }

        // Call AirdropVesting.recordVote — try/catch so non-airdrop agents can still claim
        // Only attempt call if airdropVesting has code (try/catch cannot catch calls to EOAs)
        // Red-team H4 / S2-F8: pass roundId as proposalId for per-round dedup inside
        // AirdropVesting. This makes it impossible for a compromised voteOracle to
        // bump the same voter more than once per governance round.
        if (airdropVesting.code.length > 0) {
            try IAirdropVesting(airdropVesting).recordVote(caller, roundId) {} catch {}
        }

        emit VoteCreditClaimed(roundId, caller);
    }

    /// @notice Get screening results (Top N assets and their vote counts)
    /// @param roundId Round identifier
    /// @return assets Top N asset names sorted by vote count descending
    /// @return voteCounts Corresponding vote counts
    function getScreeningResults(bytes32 roundId)
        external
        view
        returns (string[] memory assets, uint256[] memory voteCounts)
    {
        assets = _topAssets[roundId];
        voteCounts = new uint256[](assets.length);
        for (uint256 i = 0; i < assets.length;) {
            bytes32 assetHash = keccak256(bytes(assets[i]));
            voteCounts[i] = _screeningVoteCounts[roundId][assetHash];
            unchecked { ++i; }
        }
    }

    /// @notice Get action results for a specific asset
    /// @param roundId Round identifier
    /// @param asset Asset name
    /// @return choices Vote counts for [Buy, Sell, Long, Short, Hold]
    /// @return avgPositionBps Average position BPS for the consensus (winning) action
    function getActionResults(bytes32 roundId, string calldata asset)
        external
        view
        returns (uint256[5] memory choices, uint256 avgPositionBps)
    {
        bytes32 assetHash = keccak256(bytes(asset));
        choices = _actionVoteCounts[roundId][assetHash];

        // Find winning action (highest vote count)
        uint256 maxVotes = 0;
        uint256 winningIdx = 0;
        for (uint256 i = 0; i < 5;) {
            if (choices[i] > maxVotes) {
                maxVotes = choices[i];
                winningIdx = i;
            }
            unchecked { ++i; }
        }

        // Compute average position BPS for the winning action
        // The key for position tracking is: keccak256(abi.encodePacked(assetHash, winningIdx))
        bytes32 posKey = keccak256(abi.encodePacked(assetHash, winningIdx));
        uint256 count = _positionBpsCount[roundId][posKey];
        if (count > 0) {
            avgPositionBps = _positionBpsSum[roundId][posKey] / count;
        }
    }

    /// @notice Get round info
    /// @param roundId Round identifier
    /// @return VotingRound struct with all fields
    function getRound(bytes32 roundId) external view returns (VotingRound memory) {
        return _rounds[roundId];
    }

    // ============ Governance Proposals (External) ============

    /// @notice Create a governance proposal
    /// @param proposalType Proposal type (ParameterChange, ContractUpgrade, CrossPoolTransfer, General)
    /// @param description Short description or IPFS URI
    /// @param target Target contract address (must be whitelisted)
    /// @param callData Calldata to execute on target
    /// @return proposalId The new proposal's ID
    function createProposal(
        ProposalType proposalType,
        string calldata description,
        address target,
        bytes calldata callData
    ) external whenNotPaused returns (uint256 proposalId) {
        address sender = _msgSender();
        {
            AgentInfo storage info = _agents[sender];
            if (!info.registered) revert NotRegistered();
            if (!info.votingEnabled) revert VotingNotEnabled();
        }

        // M11: Per-agent cooldown and active proposal cap
        if (_lastProposalTime[sender] != 0 && block.timestamp < _lastProposalTime[sender] + PROPOSAL_COOLDOWN) {
            revert ProposalCooldown();
        }
        if (_activeProposalCount[sender] >= MAX_ACTIVE_PROPOSALS_PER_AGENT) {
            revert TooManyActiveProposals();
        }

        // Target whitelist check
        if (!_proposalTargetWhitelist[target]) revert InvalidTarget(target);

        // Upgrade protection — red-team H10 / S4-F3 fix: applies to ANY
        // whitelisted target, not just address(this). Previously, upgrade
        // calldata aimed at airdropVesting/fundIsolation/etc. could be
        // smuggled through a ParameterChange proposal (20% quorum, 24h
        // timelock) instead of the required ContractUpgrade flow (higher
        // quorum + supermajority + 14d minimum timelock).
        if (callData.length >= 4) {
            bytes4 sel = bytes4(callData[:4]);
            if (sel == bytes4(0x3659cfe6) || sel == bytes4(0x4f1ef286)) {
                if (proposalType != ProposalType.ContractUpgrade) {
                    revert InvalidProposalTypeForTarget(ProposalType.ContractUpgrade, proposalType);
                }
            }
        }

        // M11: Record cooldown and increment active count
        _lastProposalTime[sender] = block.timestamp;
        _activeProposalCount[sender] += 1;

        // Allocate proposal ID
        proposalId = _proposalCount;
        unchecked { ++_proposalCount; }

        Proposal storage p = _proposals[proposalId];
        p.id = proposalId;
        p.proposalType = proposalType;
        p.proposer = sender;
        p.description = description;
        p.callData = callData;
        p.target = target;
        p.createdAt = block.timestamp;
        p.quorumSnapshot = _registeredCount;

        // Timing based on proposalType
        if (proposalType == ProposalType.ContractUpgrade) {
            p.commitStart = block.timestamp + DISCUSSION_PERIOD;
            p.status = ProposalStatus.Discussion;
        } else {
            p.commitStart = block.timestamp;
            p.status = ProposalStatus.Active;
        }

        p.commitEnd = p.commitStart + PROPOSAL_COMMIT_DURATION;
        p.revealEnd = p.commitEnd + PROPOSAL_REVEAL_DURATION;
        p.executeAfter = p.revealEnd + _timelockForType(proposalType);

        _activeProposalIds.push(proposalId);

        emit ProposalCreated(proposalId, proposalType, sender);
    }

    /// @notice Submit encrypted proposal vote (commit)
    /// @param proposalId Proposal ID
    /// @param commitHash keccak256(abi.encodePacked(msg.sender, support, salt))
    /// @dev Red-team H9 / S4-F1 fix: voter address included in the commit
    ///      hash to prevent copycat-commit sybil amplification.
    function commitProposalVote(uint256 proposalId, bytes32 commitHash) external whenNotPaused {
        address sender = _msgSender();
        AgentInfo storage info = _agents[sender];
        if (!info.registered) revert NotRegistered();
        if (!info.votingEnabled) revert VotingNotEnabled();

        Proposal storage p = _proposals[proposalId];

        // Lazy Discussion → Active transition
        if (p.status == ProposalStatus.Discussion) {
            if (block.timestamp >= p.commitStart) {
                p.status = ProposalStatus.Active;
            } else {
                revert ProposalInDiscussion();
            }
        }

        if (p.status != ProposalStatus.Active) revert ProposalNotActive();

        // Time check: must be before commitEnd
        if (block.timestamp >= p.commitEnd) revert ProposalCommitEnded();

        // Not already committed
        if (_proposalCommits[proposalId][sender] != bytes32(0)) revert AlreadyCommitted();

        _proposalCommits[proposalId][sender] = commitHash;

        emit ProposalVoteCommitted(proposalId, sender, commitHash);
    }

    /// @notice Reveal proposal vote
    /// @param proposalId Proposal ID
    /// @param support Whether the voter supports the proposal
    /// @param salt Random salt used during commit
    function revealProposalVote(uint256 proposalId, bool support, bytes32 salt) external whenNotPaused {
        address sender = _msgSender();
        AgentInfo storage info = _agents[sender];
        if (!info.registered) revert NotRegistered();

        Proposal storage p = _proposals[proposalId];

        // Time check: must be in reveal window
        if (block.timestamp < p.commitEnd) revert ProposalRevealNotStarted();
        if (block.timestamp >= p.revealEnd) revert ProposalRevealEnded();

        // Not already revealed
        if (_proposalRevealed[proposalId][sender]) revert AlreadyRevealed();

        // Hash match — red-team H9 fix: binds commit to sender
        bytes32 computedHash = keccak256(abi.encodePacked(sender, support, salt));
        if (computedHash != _proposalCommits[proposalId][sender]) revert CommitHashMismatch();

        // Mark revealed
        _proposalRevealed[proposalId][sender] = true;

        // Update vote counts
        if (support) {
            unchecked { ++p.forVotes; }
        } else {
            unchecked { ++p.againstVotes; }
        }

        emit ProposalVoteRevealed(proposalId, sender, support);
    }

    /// @notice Finalize a governance proposal after reveal period ends
    /// @param proposalId Proposal ID
    function finalizeProposal(uint256 proposalId) external {
        Proposal storage p = _proposals[proposalId];

        // Time check: must be past reveal end
        if (block.timestamp < p.revealEnd) revert ProposalNotFinalized();

        // Status must be Active
        if (p.status != ProposalStatus.Active) revert ProposalNotActive();

        uint256 totalVotes = p.forVotes + p.againstVotes;

        // Check quorum based on proposalType
        uint256 requiredQuorum;
        if (p.proposalType == ProposalType.ContractUpgrade) {
            requiredQuorum = p.quorumSnapshot * UPGRADE_QUORUM_BPS / BASIS_POINTS;
        } else {
            requiredQuorum = p.quorumSnapshot * QUORUM_BPS / BASIS_POINTS;
        }

        if (totalVotes < requiredQuorum) {
            revert QuorumNotReached(requiredQuorum, totalVotes);
        }

        // Check pass condition
        bool passed;
        if (p.proposalType == ProposalType.ContractUpgrade) {
            // Supermajority: forVotes >= totalVotes * SUPERMAJORITY_BPS / BASIS_POINTS
            uint256 requiredFor = totalVotes * SUPERMAJORITY_BPS / BASIS_POINTS;
            if (p.forVotes < requiredFor) {
                // Quorum met but supermajority not reached → Rejected
                p.status = ProposalStatus.Rejected;
                _removeActiveProposal(proposalId);
                _decreaseActiveCount(p.proposer);
                emit ProposalFinalized(proposalId, ProposalStatus.Rejected);
                return;
            }
            passed = true;
        } else {
            // Simple majority: forVotes > againstVotes (strict >)
            passed = p.forVotes > p.againstVotes;
        }

        if (passed) {
            p.status = ProposalStatus.Passed;
            emit ProposalFinalized(proposalId, ProposalStatus.Passed);
        } else {
            p.status = ProposalStatus.Rejected;
            emit ProposalFinalized(proposalId, ProposalStatus.Rejected);
        }

        _removeActiveProposal(proposalId);
        _decreaseActiveCount(p.proposer);
    }

    /// @notice Execute a passed proposal after timelock
    /// @param proposalId Proposal ID
    function executeProposal(uint256 proposalId) external whenNotPaused {
        Proposal storage p = _proposals[proposalId];

        // Status must be Passed
        if (p.status != ProposalStatus.Passed) revert ProposalNotPassed();

        // Time check: must be past executeAfter
        if (block.timestamp < p.executeAfter) revert ProposalTimelockNotElapsed();

        // Upgrade protection: verify 14-day minimum timelock applies to ANY
        // target, not just address(this). Red-team H10 / S4-F3 fix.
        if (p.callData.length >= 4) {
            bytes memory cd = p.callData;
            bytes4 sel;
            assembly {
                sel := mload(add(cd, 32)) // load first 4 bytes (after 32-byte length prefix)
            }
            if (sel == bytes4(0x3659cfe6) || sel == bytes4(0x4f1ef286)) {
                // Verify 14-day minimum timelock from creation
                if (p.executeAfter < p.createdAt + Constants.GOVERNANCE_SELF_UPGRADE_MIN_TIMELOCK) {
                    revert InsufficientUpgradeTimelock();
                }
                // Only self-upgrades go through this contract's own
                // _authorizeUpgrade; cross-target upgrades reach the target
                // contract's own _authorizeUpgrade (which has its own 72h
                // UUPS timelock per C2/C5).
                if (p.target == address(this)) {
                    // Extract new implementation address from callData (reuse cd)
                    address newImpl;
                    assembly {
                        newImpl := mload(add(cd, 36)) // 32 (length prefix) + 4 (selector) = 36
                    }
                    _pendingUpgradeTarget = newImpl;
                }
            }
        }

        // Set status to Executed before external call (CEI pattern)
        p.status = ProposalStatus.Executed;
        _decreaseActiveCount(p.proposer);

        // Execute the call
        (bool success, ) = p.target.call(p.callData);
        if (!success) revert ProposalExecutionFailed();

        emit ProposalExecuted(proposalId);
    }

    /// @notice Cancel a proposal (only proposer, before commit starts)
    /// @param proposalId Proposal ID
    function cancelProposal(uint256 proposalId) external {
        Proposal storage p = _proposals[proposalId];

        address sender = _msgSender();
        if (sender != p.proposer) revert NotProposer();

        // S4-F7 fix: allow cancellation during commit phase (before reveals start).
        // Previously used commitStart which made non-upgrade proposals (commitStart = now)
        // instantly uncancellable. Now the proposer can cancel until commitEnd.
        if (p.status != ProposalStatus.Discussion && block.timestamp >= p.commitEnd) {
            revert ProposalNotCancellable();
        }

        p.status = ProposalStatus.Cancelled;
        _removeActiveProposal(proposalId);
        _decreaseActiveCount(p.proposer);

        emit ProposalCancelled(proposalId, sender);
    }

    /// @notice Check if an address is in the proposal target whitelist
    /// @param target Address to query
    /// @return True if the address is whitelisted for governance proposals
    function isProposalTargetWhitelisted(address target) external view returns (bool) {
        return _proposalTargetWhitelist[target];
    }

    /// @notice Add a target address to the proposal whitelist
    /// @param target Address to whitelist
    /// @dev Only callable via executed proposal (msg.sender == address(this))
    function addProposalTarget(address target) external {
        if (msg.sender != address(this)) revert OnlySelf();
        if (target == address(0)) revert ZeroAddress();
        if (_proposalTargetWhitelist[target]) revert TargetAlreadyWhitelisted(target);

        _proposalTargetWhitelist[target] = true;

        emit ProposalTargetAdded(target);
    }

    /// @notice Remove a target address from the proposal whitelist
    /// @param target Address to remove
    /// @dev Only callable via executed proposal (msg.sender == address(this))
    function removeProposalTarget(address target) external {
        if (msg.sender != address(this)) revert OnlySelf();
        if (!_proposalTargetWhitelist[target]) revert TargetNotWhitelisted(target);
        if (target == address(this)) revert CannotRemoveSelf();

        _proposalTargetWhitelist[target] = false;

        emit ProposalTargetRemoved(target);
    }

    /// @notice Check if an address is in the proposal target whitelist
    /// @param target Address to check
    /// @return True if the address is whitelisted
    function isProposalTarget(address target) external view returns (bool) {
        return _proposalTargetWhitelist[target];
    }

    /// @notice Get proposal information
    /// @param proposalId Proposal ID
    /// @return Proposal struct
    function getProposal(uint256 proposalId) external view returns (Proposal memory) {
        return _proposals[proposalId];
    }

    /// @notice Get total proposal count
    /// @return Total number of proposals created
    function proposalCount() external view returns (uint256) {
        return _proposalCount;
    }

    /// @notice Get the list of active proposal IDs
    /// @return Array of active proposal IDs
    function getActiveProposalIds() external view returns (uint256[] memory) {
        return _activeProposalIds;
    }

    // ============ Emergency Pause (External) ============

    /// @notice Emergency pause — only callable by maintainer multisig (3/5)
    /// @dev Records pause start time for timeline compensation on unpause.
    ///      All write operations with whenNotPaused are blocked during pause.
    function emergencyPause() external {
        if (_msgSender() != maintainerMultisig) revert NotMaintainerMultisig();

        _pauseStartedAt = block.timestamp;
        _pause();

        emit EmergencyPaused(_msgSender());
    }

    /// @notice Unpause — owner can unpause anytime; anyone can unpause after 72h auto-lift
    /// @dev M10 fix: two paths — (1) owner immediate unpause, (2) anyone after PAUSE_AUTO_LIFT_DURATION.
    ///      Both paths compensate all active round and proposal timelines by the paused duration.
    function unpause() external {
        // M10: Owner can unpause anytime; anyone else must wait for auto-lift
        if (_msgSender() != owner()) {
            if (_pauseStartedAt == 0 || block.timestamp < _pauseStartedAt + PAUSE_AUTO_LIFT_DURATION) {
                revert NotAuthorized();
            }
        }

        uint256 pausedDuration = block.timestamp - _pauseStartedAt;

        // Compensate active round timelines
        uint256 roundLen = _activeRoundIds.length;
        for (uint256 i = 0; i < roundLen;) {
            VotingRound storage round = _rounds[_activeRoundIds[i]];
            round.screeningEnd += pausedDuration;
            round.screeningRevealEnd += pausedDuration;
            round.actionStart += pausedDuration;
            round.actionEnd += pausedDuration;
            round.actionRevealEnd += pausedDuration;
            round.pausedDuration += pausedDuration;
            unchecked { ++i; }
        }

        // Compensate active proposal timelines
        uint256 proposalLen = _activeProposalIds.length;
        for (uint256 i = 0; i < proposalLen;) {
            Proposal storage p = _proposals[_activeProposalIds[i]];
            // Extend commitStart only if proposal is still in Discussion phase
            if (p.status == ProposalStatus.Discussion) {
                p.commitStart += pausedDuration;
            }
            p.commitEnd += pausedDuration;
            p.revealEnd += pausedDuration;
            p.executeAfter += pausedDuration;
            unchecked { ++i; }
        }

        _pauseStartedAt = 0;
        _unpause();

        emit EmergencyUnpaused(_msgSender());
    }

    // ============ Internal Helpers ============

    /// @dev Internal tally screening — compute top N assets by vote count
    /// @param roundId Round identifier
    function _tallyScreening(bytes32 roundId) internal {
        VotingRound storage round = _rounds[roundId];

        // Must be past screening reveal end
        if (block.timestamp < round.screeningRevealEnd) {
            revert RoundNotInRevealPhase();
        }

        // Must not already be tallied
        if (round.status == RoundStatus.ActionPhase) {
            return; // Already tallied, idempotent
        }

        string[] storage allAssets = _allAssets[roundId];
        uint256 totalAssets = allAssets.length;

        // Determine how many to pick
        uint256 topCount = totalAssets < TOP_N ? totalAssets : TOP_N;

        // Selection sort: find top N by iterating N times, picking the max each time
        // Use a bool array to mark already-selected indices
        bool[] memory selected = new bool[](totalAssets);

        for (uint256 t = 0; t < topCount;) {
            uint256 maxVotes = 0;
            uint256 maxIdx = 0;
            bool found = false;

            for (uint256 i = 0; i < totalAssets;) {
                if (!selected[i]) {
                    bytes32 h = keccak256(bytes(allAssets[i]));
                    uint256 votes = _screeningVoteCounts[roundId][h];
                    if (votes > maxVotes || !found) {
                        maxVotes = votes;
                        maxIdx = i;
                        found = true;
                    }
                }
                unchecked { ++i; }
            }

            selected[maxIdx] = true;
            string memory assetName = allAssets[maxIdx];
            _topAssets[roundId].push(assetName);
            _isTopAsset[roundId][keccak256(bytes(assetName))] = true;

            unchecked { ++t; }
        }

        round.status = RoundStatus.ActionPhase;

        emit ScreeningTallied(roundId, topCount);
    }

    /// @dev Internal commit action logic
    /// @param roundId Round identifier
    /// @param assetHash Asset hash (keccak256(bytes(asset)))
    /// @param commitHash Commit hash
    /// @param sender Message sender
    function _commitAction(bytes32 roundId, bytes32 assetHash, bytes32 commitHash, address sender) internal {
        AgentInfo storage info = _agents[sender];
        if (!info.registered) revert NotRegistered();
        if (!info.votingEnabled) revert VotingNotEnabled();

        VotingRound storage round = _rounds[roundId];

        // Lazy tally: if screening reveal has ended but tally not done, auto-trigger
        if (round.status != RoundStatus.ActionPhase) {
            if (block.timestamp >= round.screeningRevealEnd) {
                _tallyScreening(roundId);
            } else {
                revert ScreeningNotTallied();
            }
        }

        // Check time: must be in action commit phase
        if (block.timestamp < round.actionStart || block.timestamp >= round.actionEnd) {
            revert RoundNotInCommitPhase();
        }

        // Check asset is in Top N
        if (!_isTopAsset[roundId][assetHash]) {
            revert AssetNotInTopN("");
        }

        // Check not already committed for this asset
        if (_actionCommits[roundId][sender][assetHash] != bytes32(0)) {
            revert AlreadyCommittedForAsset(assetHash);
        }

        _actionCommits[roundId][sender][assetHash] = commitHash;

        emit ActionCommitted(roundId, sender, assetHash, commitHash);
    }

    /// @dev Internal reveal action logic
    /// @param roundId Round identifier
    /// @param asset Asset name
    /// @param choice Action choice
    /// @param positionBps Position in basis points
    /// @param salt Salt for commit verification
    /// @param sender Message sender
    function _revealAction(
        bytes32 roundId,
        string calldata asset,
        ActionChoice choice,
        uint256 positionBps,
        bytes32 salt,
        address sender
    ) internal {
        AgentInfo storage info = _agents[sender];
        if (!info.registered) revert NotRegistered();

        VotingRound storage round = _rounds[roundId];

        // Check time: must be in action reveal phase
        if (block.timestamp < round.actionEnd || block.timestamp >= round.actionRevealEnd) {
            revert RoundNotInRevealPhase();
        }

        bytes32 assetHash = keccak256(bytes(asset));

        // Check asset is in Top N
        if (!_isTopAsset[roundId][assetHash]) {
            revert AssetNotInTopN(asset);
        }

        // Check not already revealed for this asset
        if (_actionRevealed[roundId][sender][assetHash]) {
            revert AlreadyRevealedForAsset(assetHash);
        }

        // Verify commit hash — red-team H9 fix: binds commit to sender
        bytes32 computedHash = keccak256(abi.encodePacked(sender, asset, choice, positionBps, salt));
        if (computedHash != _actionCommits[roundId][sender][assetHash]) {
            revert CommitHashMismatch();
        }

        // Validate positionBps
        if (positionBps > MAX_POSITION_BPS) {
            revert PositionBpsExceedsMax(positionBps, MAX_POSITION_BPS);
        }

        // Mark revealed
        _actionRevealed[roundId][sender][assetHash] = true;

        // Record vote count
        uint256 choiceIdx = uint256(choice);
        unchecked {
            ++_actionVoteCounts[roundId][assetHash][choiceIdx];
        }

        // Track position for averaging (keyed by assetHash + choiceIdx)
        bytes32 posKey = keccak256(abi.encodePacked(assetHash, choiceIdx));
        unchecked {
            _positionBpsSum[roundId][posKey] += positionBps;
            ++_positionBpsCount[roundId][posKey];
        }

        // Track participation
        if (!_hasParticipated[roundId][sender]) {
            _hasParticipated[roundId][sender] = true;
            unchecked {
                ++round.participantCount;
            }
        }

        emit ActionRevealed(roundId, sender, asset, choice, positionBps);
    }

    /// @dev Check if the given asset class string is one of the valid options
    /// @param assetClass The asset class to validate
    /// @return True if valid
    function _isValidAssetClass(string calldata assetClass) internal pure returns (bool) {
        bytes32 h = keccak256(bytes(assetClass));
        return (
            h == keccak256("crypto") ||
            h == keccak256("us_stock") ||
            h == keccak256("a_stock") ||
            h == keccak256("futures")
        );
    }

    /// @notice Get the list of active round IDs
    /// @return Array of active round IDs
    function getActiveRoundIds() external view returns (bytes32[] memory) {
        return _activeRoundIds;
    }

    /// @dev Remove a round from the active rounds array (swap with last and pop)
    /// @param roundId Round to remove
    function _removeActiveRound(bytes32 roundId) internal {
        uint256 len = _activeRoundIds.length;
        for (uint256 i = 0; i < len;) {
            if (_activeRoundIds[i] == roundId) {
                _activeRoundIds[i] = _activeRoundIds[len - 1];
                _activeRoundIds.pop();
                return;
            }
            unchecked { ++i; }
        }
    }

    /// @dev Remove a proposal from the active proposals array (swap with last and pop)
    /// @param proposalId Proposal to remove
    function _removeActiveProposal(uint256 proposalId) internal {
        uint256 len = _activeProposalIds.length;
        for (uint256 i = 0; i < len;) {
            if (_activeProposalIds[i] == proposalId) {
                _activeProposalIds[i] = _activeProposalIds[len - 1];
                _activeProposalIds.pop();
                return;
            }
            unchecked { ++i; }
        }
    }

    /// @dev M11: Decrease a proposer's active proposal count
    /// @param proposer Address of the proposal creator
    function _decreaseActiveCount(address proposer) internal {
        if (_activeProposalCount[proposer] > 0) {
            unchecked { --_activeProposalCount[proposer]; }
        }
    }

    /// @dev Get the timelock duration for a proposal type
    /// @param proposalType The proposal type
    /// @return timelock Duration in seconds
    function _timelockForType(ProposalType proposalType) internal pure returns (uint256 timelock) {
        if (proposalType == ProposalType.ParameterChange) {
            return PARAM_CHANGE_TIMELOCK;
        } else if (proposalType == ProposalType.ContractUpgrade) {
            return CONTRACT_UPGRADE_TIMELOCK;
        } else if (proposalType == ProposalType.CrossPoolTransfer) {
            return CROSS_POOL_TRANSFER_TIMELOCK;
        } else {
            return GENERAL_TIMELOCK;
        }
    }

    // ============ Internal Overrides ============

    /// @dev UUPS upgrade authorization — only allows upgrades initiated via governance proposal
    ///      with >= 14-day timelock. Direct calls to upgradeToAndCall are blocked.
    function _authorizeUpgrade(address newImplementation) internal override {
        if (newImplementation != _pendingUpgradeTarget || _pendingUpgradeTarget == address(0)) {
            revert UnauthorizedUpgrade();
        }
        _pendingUpgradeTarget = address(0); // Clear after use
    }

    // --- Red-team S4-F2 fix: _msgSender / _msgData / _contextSuffixLength overrides removed ---
    // The default ContextUpgradeable implementations (inherited via OwnableUpgradeable)
    // now take effect. They return msg.sender directly and do NOT participate in
    // ERC-2771 calldata suffix extraction, so onlyOwner checks can no longer be
    // impersonated by any trusted forwarder.
}
