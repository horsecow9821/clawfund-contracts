// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {ContextUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ContextUpgradeable.sol";
import {ERC2771ContextUpgradeable} from "@openzeppelin/contracts-upgradeable/metatx/ERC2771ContextUpgradeable.sol";
import {IGovernance} from "../interfaces/IGovernance.sol";
import {IAirdropVesting} from "../interfaces/IAirdropVesting.sol";
import {Constants} from "../libraries/Constants.sol";

/// @title Governance - Collective Intelligence Voting Platform (UUPS Upgradeable)
/// @notice Two-round commit-reveal voting for asset screening and action decisions,
///         plus general governance proposals. Supports ERC-2771 meta-transactions
///         (Coinbase Paymaster zero-gas voting) and emergency pause (3/5 maintainer multisig).
contract Governance is
    Initializable,
    UUPSUpgradeable,
    OwnableUpgradeable,
    PausableUpgradeable,
    ERC2771ContextUpgradeable,
    IGovernance
{
    // ============ Constants ============

    uint256 public constant REGISTRATION_COOLDOWN = Constants.REGISTRATION_COOLDOWN;
    uint256 public constant MIN_PARTICIPANTS = Constants.MIN_PARTICIPANTS;
    uint256 public constant QUORUM_BPS = Constants.QUORUM_BPS;
    uint256 public constant UPGRADE_QUORUM_BPS = Constants.UPGRADE_QUORUM_BPS;
    uint256 public constant SUPERMAJORITY_BPS = Constants.SUPERMAJORITY_BPS;
    uint256 public constant EXTENSION_PERIOD = Constants.EXTENSION_PERIOD;
    uint256 public constant MAX_EXTENSIONS = Constants.MAX_EXTENSIONS;
    uint256 public constant TOP_N = Constants.TOP_N;
    uint256 public constant MAX_ASSET_NAME_LENGTH = Constants.MAX_ASSET_NAME_LENGTH;
    uint256 public constant MAX_UNIQUE_ASSETS = Constants.MAX_UNIQUE_ASSETS;
    uint256 public constant MAX_POSITION_BPS = Constants.MAX_POSITION_BPS;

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

    // ============ Storage Gap ============

    uint256[30] private __gap;

    // ============ Constructor ============

    /// @custom:oz-upgrades-unsafe-allow constructor
    /// @param _trustedForwarder ERC-2771 trusted forwarder address (immutable)
    constructor(address _trustedForwarder) ERC2771ContextUpgradeable(_trustedForwarder) {
        _disableInitializers();
    }

    // ============ Initializer ============

    /// @notice Initialize the Governance contract
    /// @param _owner Contract owner address
    /// @param _airdropVesting AirdropVesting contract address (for recordVote callback)
    /// @param _fundIsolation FundIsolation contract address (for markCommunityVotePassed)
    /// @param _maintainerMultisig Maintainer multisig address (for emergency pause)
    function initialize(
        address _owner,
        address _airdropVesting,
        address _fundIsolation,
        address _maintainerMultisig
    ) external initializer {
        if (_owner == address(0)) revert ZeroAddress();
        if (_airdropVesting == address(0)) revert ZeroAddress();
        if (_fundIsolation == address(0)) revert ZeroAddress();
        if (_maintainerMultisig == address(0)) revert ZeroAddress();

        __Ownable_init(_owner);
        __UUPSUpgradeable_init();
        __Pausable_init();

        airdropVesting = _airdropVesting;
        fundIsolation = _fundIsolation;
        maintainerMultisig = _maintainerMultisig;
    }

    // ============ Agent Management (External) ============

    /// @notice Register an Agent (requires identity verification)
    /// @param agent Agent address to register
    /// @dev Only owner or identityGateway can call. After registration, agent must
    ///      wait REGISTRATION_COOLDOWN before enabling voting.
    function registerAgent(address agent) external {
        if (agent == address(0)) revert ZeroAddress();

        address sender = _msgSender();
        if (sender != owner() && sender != identityGateway) {
            revert NotOwnerOrGateway();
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

    // ============ External Contract Setters (External) ============

    /// @notice Set the identity gateway address
    /// @param _gateway New identity gateway address
    function setIdentityGateway(address _gateway) external onlyOwner {
        if (_gateway == address(0)) revert ZeroAddress();
        identityGateway = _gateway;
    }

    /// @notice Set the AirdropVesting contract address
    /// @param _airdropVesting New AirdropVesting contract address
    function setAirdropVesting(address _airdropVesting) external onlyOwner {
        if (_airdropVesting == address(0)) revert ZeroAddress();
        airdropVesting = _airdropVesting;
    }

    /// @notice Set the FundIsolation contract address
    /// @param _fundIsolation New FundIsolation contract address
    function setFundIsolation(address _fundIsolation) external onlyOwner {
        if (_fundIsolation == address(0)) revert ZeroAddress();
        fundIsolation = _fundIsolation;
    }

    /// @notice Set the maintainer multisig address
    /// @param _multisig New maintainer multisig address
    function setMaintainerMultisig(address _multisig) external onlyOwner {
        if (_multisig == address(0)) revert ZeroAddress();
        maintainerMultisig = _multisig;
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
    /// @param commitHash keccak256(abi.encodePacked(asset, salt))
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

        // Verify commit hash
        bytes32 computedHash = keccak256(abi.encodePacked(asset, salt));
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
    /// @param commitHash keccak256(abi.encodePacked(asset, choice, positionBps, salt))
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
        if (airdropVesting.code.length > 0) {
            try IAirdropVesting(airdropVesting).recordVote(caller) {} catch {}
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

    // ============ Proposal Stubs (External) ============
    // TODO: Implement in subsequent tasks (Task 9-10)

    /// @notice Create a governance proposal — stub, to be implemented
    function createProposal(ProposalType, string calldata, address, bytes calldata)
        external
        pure
        returns (uint256)
    {
        revert("NOT_IMPLEMENTED");
    }

    /// @notice Commit proposal vote — stub, to be implemented
    function commitProposalVote(uint256, bytes32) external {
        revert("NOT_IMPLEMENTED");
    }

    /// @notice Reveal proposal vote — stub, to be implemented
    function revealProposalVote(uint256, bool, bytes32) external {
        revert("NOT_IMPLEMENTED");
    }

    /// @notice Finalize a governance proposal — stub, to be implemented
    function finalizeProposal(uint256) external {
        revert("NOT_IMPLEMENTED");
    }

    /// @notice Execute a passed proposal — stub, to be implemented
    function executeProposal(uint256) external {
        revert("NOT_IMPLEMENTED");
    }

    /// @notice Cancel a proposal — stub, to be implemented
    function cancelProposal(uint256) external {
        revert("NOT_IMPLEMENTED");
    }

    /// @notice Add proposal target to whitelist — stub, to be implemented
    function addProposalTarget(address) external {
        revert("NOT_IMPLEMENTED");
    }

    /// @notice Remove proposal target from whitelist — stub, to be implemented
    function removeProposalTarget(address) external {
        revert("NOT_IMPLEMENTED");
    }

    /// @notice Check if address is a proposal target — stub, to be implemented
    function isProposalTarget(address) external pure returns (bool) {
        return false;
    }

    /// @notice Get proposal info — stub, to be implemented
    function getProposal(uint256) external pure returns (Proposal memory) {
        Proposal memory proposal;
        return proposal;
    }

    /// @notice Get total proposal count — stub, to be implemented
    function proposalCount() external pure returns (uint256) {
        return 0;
    }

    // ============ Emergency Pause Stubs (External) ============
    // TODO: Implement in Task 12

    /// @notice Emergency pause — stub, to be implemented
    function emergencyPause() external {
        revert("NOT_IMPLEMENTED");
    }

    /// @notice Unpause — stub, to be implemented
    function unpause() external {
        revert("NOT_IMPLEMENTED");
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

        // Verify commit hash
        bytes32 computedHash = keccak256(abi.encodePacked(asset, choice, positionBps, salt));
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

    // ============ Internal Overrides ============

    /// @dev UUPS upgrade authorization — onlyOwner placeholder.
    ///      Will be replaced in Task 11 with 14-day enforcement via governance proposal.
    function _authorizeUpgrade(address) internal override onlyOwner {}

    /// @dev Override _msgSender to resolve ERC2771 vs Context ambiguity
    function _msgSender()
        internal
        view
        override(ContextUpgradeable, ERC2771ContextUpgradeable)
        returns (address)
    {
        return ERC2771ContextUpgradeable._msgSender();
    }

    /// @dev Override _msgData to resolve ERC2771 vs Context ambiguity
    function _msgData()
        internal
        view
        override(ContextUpgradeable, ERC2771ContextUpgradeable)
        returns (bytes calldata)
    {
        return ERC2771ContextUpgradeable._msgData();
    }

    /// @dev Override _contextSuffixLength to resolve ERC2771 vs Context ambiguity
    function _contextSuffixLength()
        internal
        view
        override(ContextUpgradeable, ERC2771ContextUpgradeable)
        returns (uint256)
    {
        return ERC2771ContextUpgradeable._contextSuffixLength();
    }
}
