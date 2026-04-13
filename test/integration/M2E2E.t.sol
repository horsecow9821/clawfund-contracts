// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test, console} from "forge-std/Test.sol";
import {IGovernance} from "../../src/interfaces/IGovernance.sol";
import {IIdentityGateway} from "../../src/interfaces/IIdentityGateway.sol";
import {IOPCToken} from "../../src/interfaces/IOPCToken.sol";

/// @title M2E2E - End-to-end integration test for M2 governance on Base Sepolia fork
/// @notice Forks Base Sepolia and tests the FULL M2 governance flow:
///         - Agent registration via IdentityGateway
///         - Two-round commit-reveal voting (screening + action)
///         - General governance proposal lifecycle (create, vote, finalize, execute)
///         Uses vm.warp to fast-forward through all time-gated phases.
///         Run with: forge test --match-path test/integration/M2E2E.t.sol --fork-url $BASE_SEPOLIA_RPC -vvv
contract M2E2ETest is Test {
    // ============ Contract Addresses (Base Sepolia) ============

    address constant GOVERNANCE = 0xb6F7B3d05958b7D9cb4Dc3dfe5d8E4e70Cc14100;
    address constant IDENTITY_GATEWAY = 0x9493ac82942F27f70f3f8697b5efbE4a4cd02844;
    address constant OPC_TOKEN = 0xcdCF37eEd3f1966262f51372acd0ee0e4d9808a6;
    address constant FUND_ISOLATION = 0x51F002BcbDBc013161812d7E47539F2119eC6af4;
    address constant BURN_MANAGER = 0x5b53e27a2069d4ac529bfb231A58e82424641BfC;

    // ============ Key Addresses ============

    /// @dev Deployer = Owner = Multisig on testnet
    address constant DEPLOYER = 0x8bD01d1b713a9556C5DE7C814423baa0Ffc8425e;

    /// @dev Verifier address on IdentityGateway (VERIFIER_HOT_WALLET from deployment)
    address constant VERIFIER = 0x76A25B7A19258Ba454d23Dbcf80E9E689f219583;

    // ============ Constants ============

    uint256 constant NUM_AGENTS = 55; // > MIN_PARTICIPANTS (50)
    // NOTE: The deployed Governance on Sepolia was compiled with REGISTRATION_COOLDOWN = 7 days
    // (before the Constants.sol change to 3 days). Mainnet deployment will use 3 days.
    uint256 constant REGISTRATION_COOLDOWN = 7 days;
    uint256 constant DISCUSSION_PERIOD = 7 days;
    uint256 constant PROPOSAL_COMMIT_DURATION = 3 days;
    uint256 constant PROPOSAL_REVEAL_DURATION = 2 days;
    uint256 constant PARAM_CHANGE_TIMELOCK = 24 hours;
    uint256 constant SCREENING_DURATION = 2 hours;
    uint256 constant REVEAL_DURATION = 1 hours;
    uint256 constant ACTION_DURATION = 2 hours;

    // ============ Test State ============

    address[] internal agents;

    // ============ Setup ============

    function setUp() public {
        // Skip when no fork URL is available (plain `forge test` without --fork-url).
        string memory rpcUrl;
        try vm.envString("BASE_SEPOLIA_RPC") returns (string memory url) {
            rpcUrl = url;
        } catch {
            vm.skip(true);
            return;
        }
        if (bytes(rpcUrl).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpcUrl);

        // CT-DEF-1: M2 (Governance + IdentityGateway) has not been redeployed
        // after Batch 4 H9 fix (voter address in commit hash). The deployed
        // Sepolia Governance still uses the old format. Skip until M2 is
        // redeployed with the fixed Governance on the latest M1 address set.
        // TODO: Remove vm.skip after M2 Sepolia redeployment.
        vm.skip(true);
        return;

        // Generate NUM_AGENTS deterministic agent addresses.
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            agents.push(address(uint160(0x1000 + i)));
        }
    }

    // ============ Internal Helpers ============

    /// @dev Register all agents via IdentityGateway batch, warp past cooldown, enable voting.
    function _registerAndEnableAllAgents() internal {
        vm.prank(VERIFIER);
        IIdentityGateway(IDENTITY_GATEWAY).registerAgentBatch(agents);

        vm.warp(block.timestamp + REGISTRATION_COOLDOWN + 1);

        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            vm.prank(agents[i]);
            IGovernance(GOVERNANCE).enableVoting();
        }
    }

    /// @dev Return the screening asset name for a given agent index.
    ///      BTC/USDT (15), ETH/USDT (12), SOL/USDT (11), AVAX/USDT (10), DOGE/USDT (7)
    function _screeningAssetForAgent(uint256 agentIdx) internal pure returns (string memory) {
        if (agentIdx < 15) return "BTC/USDT";
        if (agentIdx < 27) return "ETH/USDT";
        if (agentIdx < 38) return "SOL/USDT";
        if (agentIdx < 48) return "AVAX/USDT";
        return "DOGE/USDT";
    }

    /// @dev Submit screening commits for all agents.
    function _doScreeningCommit(bytes32 roundId) internal {
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            bytes32 salt = bytes32(uint256(i + 1));
            string memory asset = _screeningAssetForAgent(i);
            // CT-DEF-1 fix: H9 requires voter address in commit hash
            bytes32 commitHash = keccak256(abi.encodePacked(agents[i], asset, salt));

            vm.prank(agents[i]);
            IGovernance(GOVERNANCE).commitScreening(roundId, commitHash);
        }
    }

    /// @dev Reveal screening votes for all agents.
    function _doScreeningReveal(bytes32 roundId) internal {
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            bytes32 salt = bytes32(uint256(i + 1));
            string memory asset = _screeningAssetForAgent(i);

            vm.prank(agents[i]);
            IGovernance(GOVERNANCE).revealScreening(roundId, asset, salt);
        }
    }

    /// @dev Return action choice and positionBps for a given agent index.
    ///      35 Buy @ 50%, 10 Sell @ 30%, 10 Hold @ 0%
    function _actionParamsForAgent(uint256 agentIdx)
        internal
        pure
        returns (IGovernance.ActionChoice choice, uint256 positionBps)
    {
        if (agentIdx < 35) {
            return (IGovernance.ActionChoice.Buy, 5000);
        } else if (agentIdx < 45) {
            return (IGovernance.ActionChoice.Sell, 3000);
        } else {
            return (IGovernance.ActionChoice.Hold, 0);
        }
    }

    /// @dev Submit action commits for all agents on BTC/USDT.
    function _doActionCommit(bytes32 roundId) internal {
        string memory actionAsset = "BTC/USDT";
        bytes32 assetHash = keccak256(bytes(actionAsset));

        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            bytes32 salt = bytes32(uint256(i + 100));
            (IGovernance.ActionChoice choice, uint256 posBps) = _actionParamsForAgent(i);

            bytes32 commitHash = keccak256(
                abi.encodePacked(actionAsset, uint8(choice), posBps, salt)
            );

            vm.prank(agents[i]);
            IGovernance(GOVERNANCE).commitAction(roundId, assetHash, commitHash);
        }
    }

    /// @dev Reveal action votes for all agents on BTC/USDT.
    function _doActionReveal(bytes32 roundId) internal {
        string memory actionAsset = "BTC/USDT";

        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            bytes32 salt = bytes32(uint256(i + 100));
            (IGovernance.ActionChoice choice, uint256 posBps) = _actionParamsForAgent(i);

            vm.prank(agents[i]);
            IGovernance(GOVERNANCE).revealAction(roundId, actionAsset, choice, posBps, salt);
        }
    }

    /// @dev Submit proposal vote commits for all agents.
    /// @param proposalId The proposal ID
    /// @param yesCount Number of agents voting yes (remaining vote no)
    /// @param saltOffset Offset for salt uniqueness across tests
    /// @return salts Array of salts used (needed for reveal)
    /// @return isYes Array of vote directions (needed for reveal)
    function _doProposalCommit(
        uint256 proposalId,
        uint256 yesCount,
        uint256 saltOffset
    ) internal returns (bytes32[] memory salts, bool[] memory isYes) {
        salts = new bytes32[](NUM_AGENTS);
        isYes = new bool[](NUM_AGENTS);

        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            salts[i] = bytes32(uint256(i + saltOffset));
            isYes[i] = (i < yesCount);

            // CT-DEF-1 fix: H9 requires voter address in commit hash
            bytes32 commitHash = keccak256(abi.encodePacked(agents[i], isYes[i], salts[i]));
            vm.prank(agents[i]);
            IGovernance(GOVERNANCE).commitProposalVote(proposalId, commitHash);
        }
    }

    /// @dev Reveal proposal votes for all agents.
    function _doProposalReveal(
        uint256 proposalId,
        bytes32[] memory salts,
        bool[] memory isYes
    ) internal {
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            vm.prank(agents[i]);
            IGovernance(GOVERNANCE).revealProposalVote(proposalId, isYes[i], salts[i]);
        }
    }

    // ====================================================================
    // Test 1: Full Voting Round Lifecycle
    // ====================================================================

    /// @notice End-to-end test of a complete voting round on Base Sepolia fork:
    ///         register 55 agents, screening commit-reveal, tally, action commit-reveal,
    ///         finalize, and claim vote credit.
    function test_fullVotingRoundLifecycle() public {
        // ----------------------------------------------------------
        // Step 1-3: Register agents, warp past cooldown, enable voting
        // ----------------------------------------------------------
        _registerAndEnableAllAgents();

        // Verify registration and voting
        for (uint256 i = 0; i < 3; i++) {
            assertTrue(
                IGovernance(GOVERNANCE).isRegistered(agents[i]),
                "Agent should be registered"
            );
        }
        assertEq(
            IGovernance(GOVERNANCE).totalVotingAgents(),
            NUM_AGENTS,
            "All agents should have voting enabled"
        );

        // ----------------------------------------------------------
        // Step 4: Create a voting round (owner = deployer/multisig)
        // ----------------------------------------------------------
        bytes32 roundId = keccak256("2026-04-01_crypto_daily_e2e");
        uint256 roundStart = block.timestamp;

        vm.prank(DEPLOYER);
        IGovernance(GOVERNANCE).createRound(
            roundId,
            "crypto",
            roundStart,
            SCREENING_DURATION,
            REVEAL_DURATION,
            ACTION_DURATION
        );

        // Verify round was created
        IGovernance.VotingRound memory round = IGovernance(GOVERNANCE).getRound(roundId);
        assertEq(round.roundId, roundId, "Round ID should match");
        assertEq(round.screeningStart, roundStart, "Screening start should match");

        // ----------------------------------------------------------
        // Step 5: Screening commit phase
        // ----------------------------------------------------------
        _doScreeningCommit(roundId);

        // ----------------------------------------------------------
        // Step 6-7: Warp to reveal phase, then reveal
        // ----------------------------------------------------------
        vm.warp(roundStart + SCREENING_DURATION);
        _doScreeningReveal(roundId);

        // ----------------------------------------------------------
        // Step 8: Warp past screening reveal end, tally, verify results
        // ----------------------------------------------------------
        vm.warp(roundStart + SCREENING_DURATION + REVEAL_DURATION);
        IGovernance(GOVERNANCE).tallyScreening(roundId);

        _verifyScreeningResults(roundId);

        // ----------------------------------------------------------
        // Step 9: Action commit phase (all agents vote on BTC/USDT)
        // ----------------------------------------------------------
        _doActionCommit(roundId);

        // ----------------------------------------------------------
        // Step 10-11: Warp to action reveal phase, then reveal
        // ----------------------------------------------------------
        vm.warp(roundStart + SCREENING_DURATION + REVEAL_DURATION + ACTION_DURATION);
        _doActionReveal(roundId);

        // ----------------------------------------------------------
        // Step 12: Warp past action reveal end, finalize
        // ----------------------------------------------------------
        vm.warp(roundStart + SCREENING_DURATION + REVEAL_DURATION + ACTION_DURATION + REVEAL_DURATION);
        IGovernance(GOVERNANCE).finalizeRound(roundId);

        _verifyFinalizedRound(roundId);

        // ----------------------------------------------------------
        // Step 13-14: Claim vote credit and verify
        // ----------------------------------------------------------
        _claimAndVerifyVoteCredits(roundId);
    }

    /// @dev Verify screening results after tally.
    function _verifyScreeningResults(bytes32 roundId) internal view {
        (string[] memory topAssets, uint256[] memory voteCounts) =
            IGovernance(GOVERNANCE).getScreeningResults(roundId);
        assertGe(topAssets.length, 5, "Should have at least 5 top assets");
        assertEq(voteCounts[0], 15, "BTC/USDT should have 15 votes (top)");

        // Verify BTC/USDT is in the top assets
        bool btcFound = false;
        for (uint256 i = 0; i < topAssets.length; i++) {
            if (keccak256(bytes(topAssets[i])) == keccak256(bytes("BTC/USDT"))) {
                btcFound = true;
                break;
            }
        }
        assertTrue(btcFound, "BTC/USDT should be in top assets");
    }

    /// @dev Verify round is finalized with correct action results.
    function _verifyFinalizedRound(bytes32 roundId) internal view {
        IGovernance.VotingRound memory finalRound = IGovernance(GOVERNANCE).getRound(roundId);
        assertEq(
            uint8(finalRound.status),
            uint8(IGovernance.RoundStatus.Finalized),
            "Round should be Finalized"
        );
        assertEq(
            finalRound.participantCount,
            NUM_AGENTS,
            "All 55 agents should have participated"
        );

        // Verify action results: Buy should be the consensus
        (uint256[5] memory actionCounts, uint256 avgPositionBps) =
            IGovernance(GOVERNANCE).getActionResults(roundId, "BTC/USDT");
        assertEq(actionCounts[0], 35, "Buy votes should be 35");
        assertEq(actionCounts[1], 10, "Sell votes should be 10");
        assertEq(actionCounts[4], 10, "Hold votes should be 10");
        assertEq(avgPositionBps, 5000, "Avg position BPS for Buy should be 5000");
    }

    /// @dev Claim vote credits for first 5 agents and verify state.
    function _claimAndVerifyVoteCredits(bytes32 roundId) internal {
        for (uint256 i = 0; i < 5; i++) {
            vm.prank(agents[i]);
            IGovernance(GOVERNANCE).claimVoteCredit(roundId);
        }

        IGovernance.AgentInfo memory agentInfo0 = IGovernance(GOVERNANCE).getAgentInfo(agents[0]);
        assertEq(agentInfo0.totalVotes, 1, "Agent 0 totalVotes should be 1 after claiming");
        assertTrue(agentInfo0.registered, "Agent 0 should still be registered");
        assertTrue(agentInfo0.votingEnabled, "Agent 0 should still have voting enabled");

        IGovernance.AgentInfo memory agentInfo5 = IGovernance(GOVERNANCE).getAgentInfo(agents[5]);
        assertEq(agentInfo5.totalVotes, 0, "Agent 5 totalVotes should be 0 (not yet claimed)");

        // Verify double-claim reverts
        vm.prank(agents[0]);
        vm.expectRevert(IGovernance.VoteCreditAlreadyClaimed.selector);
        IGovernance(GOVERNANCE).claimVoteCredit(roundId);
    }

    // ====================================================================
    // Test 2: Proposal Lifecycle (ParameterChange)
    // ====================================================================

    /// @notice End-to-end test of a governance proposal on Base Sepolia fork:
    ///         register agents, create a ParameterChange proposal, commit-reveal vote,
    ///         finalize, wait for timelock, and execute.
    function test_proposalLifecycle() public {
        // ----------------------------------------------------------
        // Step 15: Register agents and enable voting
        // ----------------------------------------------------------
        _registerAndEnableAllAgents();

        // ----------------------------------------------------------
        // Step 16: Create a ParameterChange proposal
        //          Target: Governance itself (addProposalTarget for a new address)
        // ----------------------------------------------------------
        address newTargetAddr = address(0xBEEF);
        bytes memory proposalCallData = abi.encodeWithSelector(
            IGovernance.addProposalTarget.selector,
            newTargetAddr
        );

        vm.prank(agents[0]);
        uint256 proposalId = IGovernance(GOVERNANCE).createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Add 0xBEEF to proposal target whitelist",
            GOVERNANCE,
            proposalCallData
        );

        // Verify proposal was created
        IGovernance.Proposal memory proposal = IGovernance(GOVERNANCE).getProposal(proposalId);
        assertEq(proposal.proposer, agents[0], "Proposer should be agent 0");
        assertEq(
            uint8(proposal.status),
            uint8(IGovernance.ProposalStatus.Active),
            "ParameterChange proposal should be immediately Active"
        );
        assertEq(proposal.target, GOVERNANCE, "Target should be Governance");

        // ----------------------------------------------------------
        // Step 17: Proposal commit phase (45 yes, 10 no)
        // ----------------------------------------------------------
        (bytes32[] memory salts, bool[] memory isYes) = _doProposalCommit(proposalId, 45, 500);

        // ----------------------------------------------------------
        // Step 18-19: Warp to reveal phase, then reveal
        // ----------------------------------------------------------
        vm.warp(proposal.commitEnd);
        _doProposalReveal(proposalId, salts, isYes);

        // ----------------------------------------------------------
        // Step 20: Warp past reveal end, finalize
        // ----------------------------------------------------------
        vm.warp(proposal.revealEnd);
        IGovernance(GOVERNANCE).finalizeProposal(proposalId);

        // Verify proposal passed
        IGovernance.Proposal memory finalizedProposal = IGovernance(GOVERNANCE).getProposal(proposalId);
        assertEq(
            uint8(finalizedProposal.status),
            uint8(IGovernance.ProposalStatus.Passed),
            "Proposal should be Passed (45 yes > 10 no)"
        );
        assertEq(finalizedProposal.forVotes, 45, "Should have 45 for votes");
        assertEq(finalizedProposal.againstVotes, 10, "Should have 10 against votes");

        // ----------------------------------------------------------
        // Step 21: Warp past timelock (ParameterChange = 24 hours)
        // ----------------------------------------------------------
        vm.warp(finalizedProposal.executeAfter);

        // Verify target is NOT yet whitelisted before execution
        assertFalse(
            IGovernance(GOVERNANCE).isProposalTarget(newTargetAddr),
            "New target should NOT be whitelisted before execution"
        );

        // ----------------------------------------------------------
        // Step 22: Execute the proposal
        // ----------------------------------------------------------
        IGovernance(GOVERNANCE).executeProposal(proposalId);

        // Verify proposal is now Executed
        IGovernance.Proposal memory executedProposal = IGovernance(GOVERNANCE).getProposal(proposalId);
        assertEq(
            uint8(executedProposal.status),
            uint8(IGovernance.ProposalStatus.Executed),
            "Proposal should be Executed"
        );

        // Verify the side-effect: newTargetAddr is now in the whitelist
        assertTrue(
            IGovernance(GOVERNANCE).isProposalTarget(newTargetAddr),
            "New target should be whitelisted after proposal execution"
        );
    }

    // ====================================================================
    // Test 3: Proposal Rejection (quorum met but majority votes no)
    // ====================================================================

    /// @notice Verifies that a proposal with quorum but majority 'no' votes is correctly rejected.
    function test_proposalRejection() public {
        // Register and enable agents
        _registerAndEnableAllAgents();

        // Create a General proposal
        bytes memory dummyCallData = abi.encodeWithSelector(
            IGovernance.addProposalTarget.selector,
            address(0xDEAD)
        );

        vm.prank(agents[0]);
        uint256 proposalId = IGovernance(GOVERNANCE).createProposal(
            IGovernance.ProposalType.General,
            "Dummy proposal for rejection test",
            GOVERNANCE,
            dummyCallData
        );

        IGovernance.Proposal memory proposal = IGovernance(GOVERNANCE).getProposal(proposalId);

        // Commit phase: 20 yes, 35 no (majority no)
        (bytes32[] memory salts, bool[] memory isYes) = _doProposalCommit(proposalId, 20, 1000);

        // Reveal phase
        vm.warp(proposal.commitEnd);
        _doProposalReveal(proposalId, salts, isYes);

        // Finalize
        vm.warp(proposal.revealEnd);
        IGovernance(GOVERNANCE).finalizeProposal(proposalId);

        // Verify rejection
        IGovernance.Proposal memory rejected = IGovernance(GOVERNANCE).getProposal(proposalId);
        assertEq(
            uint8(rejected.status),
            uint8(IGovernance.ProposalStatus.Rejected),
            "Proposal should be Rejected (20 yes < 35 no)"
        );
        assertEq(rejected.forVotes, 20, "Should have 20 for votes");
        assertEq(rejected.againstVotes, 35, "Should have 35 against votes");
    }
}
