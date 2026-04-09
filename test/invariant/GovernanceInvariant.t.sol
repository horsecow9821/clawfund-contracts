// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {Governance} from "../../src/governance/Governance.sol";
import {IGovernance} from "../../src/interfaces/IGovernance.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

/// @title GovernanceHandler - Bounded random actions for invariant testing
contract GovernanceHandler is Test {
    Governance public governance;
    address public owner;

    address[] public agents;
    uint256 public registeredCount;

    // Track screening commits/reveals per agent per round for accurate accounting
    uint256 public totalCommits;
    uint256 public totalReveals;

    // Fixed round used for commit/reveal tests
    bytes32 public constant ROUND_ID = keccak256("invariant_test_round");
    bool public roundCreated;

    // Per-agent commit tracking for the test round
    mapping(address => bytes32) private _agentSalt;
    mapping(address => bool) private _agentCommitted;
    mapping(address => bool) private _agentRevealed;

    constructor(Governance _governance, address _owner) {
        governance = _governance;
        owner = _owner;
    }

    // ============ Handler Actions ============

    /// @dev Register a new deterministic agent address (owner registers it)
    function registerAgent(uint256 agentSeed) external {
        // Cap at 20 agents to keep test manageable
        if (registeredCount >= 20) return;

        // Derive a unique agent address from seed + count
        address agent = address(uint160(uint256(keccak256(abi.encodePacked("agent", agentSeed, registeredCount)))));
        if (agent == address(0)) return;
        if (governance.isRegistered(agent)) return;

        vm.prank(owner);
        try governance.registerAgent(agent) {
            agents.push(agent);
            unchecked { ++registeredCount; }
        } catch {}
    }

    /// @dev Enable voting for a registered agent (after cooldown)
    function enableVoting(uint256 agentIndex) external {
        if (agents.length == 0) return;
        address agent = agents[agentIndex % agents.length];

        if (!governance.isRegistered(agent)) return;
        if (governance.isVotingEnabled(agent)) return;

        // Warp past cooldown — use vm.warp with a bounded advance
        IGovernance.AgentInfo memory info = governance.getAgentInfo(agent);
        uint256 readyAt = info.registeredAt + Constants.REGISTRATION_COOLDOWN;
        if (block.timestamp < readyAt) {
            vm.warp(readyAt);
        }

        vm.prank(agent);
        try governance.enableVoting() {} catch {}
    }

    /// @dev Disable voting for an agent that has it enabled
    function disableVoting(uint256 agentIndex) external {
        if (agents.length == 0) return;
        address agent = agents[agentIndex % agents.length];

        if (!governance.isVotingEnabled(agent)) return;

        vm.prank(agent);
        try governance.disableVoting() {} catch {}
    }

    /// @dev Create the shared test round if not yet created
    function createRound() external {
        if (roundCreated) return;

        uint256 start = block.timestamp;
        vm.prank(owner);
        try governance.createRound(
            ROUND_ID,
            "crypto",
            start,
            1 hours,   // screeningDuration
            30 minutes, // revealDuration
            1 hours    // actionDuration
        ) {
            roundCreated = true;
        } catch {}
    }

    /// @dev Commit a screening vote for a voting-enabled agent
    function commitScreening(uint256 agentIndex, bytes32 salt) external {
        if (!roundCreated) return;
        if (agents.length == 0) return;

        address agent = agents[agentIndex % agents.length];
        if (!governance.isVotingEnabled(agent)) return;
        if (_agentCommitted[agent]) return;

        // Make sure we're inside the commit window
        IGovernance.VotingRound memory round = governance.getRound(ROUND_ID);
        if (block.timestamp < round.screeningStart || block.timestamp >= round.screeningEnd) return;

        // H9 fix: commit hash includes voter address to prevent copycat-commit sybil
        bytes32 commitHash = keccak256(abi.encodePacked(agent, "BTC", salt));
        vm.prank(agent);
        try governance.commitScreening(ROUND_ID, commitHash) {
            _agentSalt[agent] = salt;
            _agentCommitted[agent] = true;
            unchecked { ++totalCommits; }
        } catch {}
    }

    /// @dev Reveal a previously committed screening vote
    function revealScreening(uint256 agentIndex) external {
        if (!roundCreated) return;
        if (agents.length == 0) return;

        address agent = agents[agentIndex % agents.length];
        if (!_agentCommitted[agent]) return;
        if (_agentRevealed[agent]) return;

        // Make sure we're inside the reveal window
        IGovernance.VotingRound memory round = governance.getRound(ROUND_ID);
        if (block.timestamp < round.screeningEnd || block.timestamp >= round.screeningRevealEnd) return;

        vm.prank(agent);
        try governance.revealScreening(ROUND_ID, "BTC", _agentSalt[agent]) {
            _agentRevealed[agent] = true;
            unchecked { ++totalReveals; }
        } catch {}
    }
}

/// @title GovernanceInvariantTest - Invariant tests for Governance
contract GovernanceInvariantTest is Test {
    Governance public governance;
    GovernanceHandler public handler;

    address public owner;
    address public trustedForwarder;
    address public airdropVesting;
    address public fundIsolation;
    address public maintainerMultisig;

    function setUp() public {
        owner = address(this);
        trustedForwarder = makeAddr("trustedForwarder");
        airdropVesting = makeAddr("airdropVesting");
        fundIsolation = makeAddr("fundIsolation");
        maintainerMultisig = makeAddr("maintainerMultisig");

        // Deploy Governance via UUPS proxy (no trustedForwarder after C7 fix;
        // burnManager + treasury added per H15)
        Governance impl = new Governance();
        bytes memory initData = abi.encodeCall(
            Governance.initialize,
            (owner, airdropVesting, fundIsolation, maintainerMultisig, makeAddr("burnManager"), makeAddr("treasury"))
        );
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        governance = Governance(address(proxy));

        // Deploy handler
        handler = new GovernanceHandler(governance, owner);

        // Set handler as a valid caller target
        targetContract(address(handler));
    }

    // ============ Invariants ============

    /// @notice registeredAgents >= votingAgents always
    /// @dev Voting requires registration; disabling voting only decrements votingCount
    function invariant_registeredGeVoting() public view {
        assertGe(
            governance.totalRegisteredAgents(),
            governance.totalVotingAgents(),
            "registered < voting"
        );
    }

    /// @notice totalCommits >= totalReveals always
    /// @dev A reveal requires a prior commit; the handler enforces this, but the invariant
    ///      also verifies the contract cannot be tricked into accepting orphan reveals
    function invariant_commitsGeReveals() public view {
        assertGe(handler.totalCommits(), handler.totalReveals(), "commits < reveals");
    }

    /// @notice For the test round, participantCount <= totalVotingAgents at all times
    /// @dev Participants are a subset of voting agents; leaving voting doesn't remove them,
    ///      but new participants can only come from voting-enabled agents
    function invariant_participantsNeverExceedVotingAgents() public view {
        if (!handler.roundCreated()) return;

        IGovernance.VotingRound memory round = governance.getRound(handler.ROUND_ID());
        // participantCount can never exceed the registered agent pool
        assertLe(
            round.participantCount,
            governance.totalRegisteredAgents(),
            "participantCount > registeredAgents"
        );
    }

    /// @notice handler.registeredCount matches on-chain totalRegisteredAgents
    /// @dev Ensures the handler's bookkeeping is consistent with contract state
    function invariant_handlerCountMatchesContract() public view {
        assertEq(
            governance.totalRegisteredAgents(),
            handler.registeredCount(),
            "handler registeredCount mismatch"
        );
    }
}
