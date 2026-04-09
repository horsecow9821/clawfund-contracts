// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {Governance} from "../../src/governance/Governance.sol";
import {IGovernance} from "../../src/interfaces/IGovernance.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract GovernanceFuzzTest is Test {
    Governance public governance;

    address public owner;
    address public trustedForwarder;
    address public airdropVesting;
    address public fundIsolation;
    address public maintainerMultisig;

    // Base address for registered agents (avoid collision with other named addresses)
    uint256 constant AGENT_ADDR_BASE = 100_000;

    function setUp() public {
        owner = address(this);
        trustedForwarder = address(1);
        airdropVesting = makeAddr("airdropVesting");
        fundIsolation = makeAddr("fundIsolation");
        maintainerMultisig = makeAddr("maintainerMultisig");

        // Deploy Governance via UUPS proxy (no trustedForwarder after C7 fix;
        // burnManager + treasury added to initial whitelist per H15)
        Governance impl = new Governance();
        bytes memory initData = abi.encodeCall(
            Governance.initialize,
            (owner, airdropVesting, fundIsolation, maintainerMultisig, makeAddr("burnManager"), makeAddr("treasury"))
        );
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        governance = Governance(address(proxy));
    }

    // ============ Internal Helpers ============

    /// @dev Register and enable a single agent (uses fixed address slot)
    function _registerAndEnableAgent(address agent) internal {
        governance.registerAgent(agent);
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN + 1);
        vm.prank(agent);
        governance.enableVoting();
    }

    /// @dev Register N agents starting at addrBase, warp cooldown, enable all.
    function _registerAndEnableNAgents(uint256 n, uint256 addrBase)
        internal
        returns (address[] memory agents)
    {
        agents = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            agents[i] = address(uint160(addrBase + i));
            governance.registerAgent(agents[i]);
        }
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN + 1);
        for (uint256 i = 0; i < n; i++) {
            vm.prank(agents[i]);
            governance.enableVoting();
        }
    }

    /// @dev Create a standard round with predictable timing.
    function _createStandardRound(bytes32 roundId) internal returns (IGovernance.VotingRound memory round) {
        uint256 start = block.timestamp + 1 hours;
        governance.createRound(roundId, "crypto", start, 4 hours, 2 hours, 4 hours);
        round = governance.getRound(roundId);
    }

    /// @dev Run a full screening round with a single agent voting for "BTC/USDT",
    ///      tally results, and return round state at actionStart.
    ///      Caller must have already registered and enabled the agent.
    function _runScreeningAndTally(bytes32 roundId, address agent)
        internal
        returns (IGovernance.VotingRound memory round)
    {
        round = _createStandardRound(roundId);

        // Commit
        vm.warp(round.screeningStart);
        bytes32 screenSalt = keccak256(abi.encodePacked("fuzz_screen_salt", roundId));
        // H9 fix: commit hash includes voter address
        bytes32 screenCommit = keccak256(abi.encodePacked(agent, "BTC/USDT", screenSalt));
        vm.prank(agent);
        governance.commitScreening(roundId, screenCommit);

        // Reveal
        vm.warp(round.screeningEnd);
        vm.prank(agent);
        governance.revealScreening(roundId, "BTC/USDT", screenSalt);

        // Tally
        vm.warp(round.screeningRevealEnd);
        governance.tallyScreening(roundId);

        round = governance.getRound(roundId);
    }

    // ============ Fuzz Test 1: Commit-Reveal Screening ============

    /// @notice Fuzz test: commit-reveal screening with arbitrary salt and asset name.
    ///         Verifies that reveal succeeds when using matching commit hash, and that
    ///         the screening vote count for that asset is incremented.
    function testFuzz_commitRevealScreening(bytes32 salt, string calldata asset) public {
        // Skip if asset is empty or exceeds MAX_ASSET_NAME_LENGTH
        uint256 assetLen = bytes(asset).length;
        vm.assume(assetLen > 0 && assetLen <= Constants.MAX_ASSET_NAME_LENGTH);

        address agent = address(uint160(AGENT_ADDR_BASE));
        _registerAndEnableAgent(agent);

        bytes32 roundId = keccak256(abi.encodePacked("fuzz_screening_round", salt));
        IGovernance.VotingRound memory round = _createStandardRound(roundId);

        // Compute commit hash matching the contract's formula (H9 fix: includes voter)
        bytes32 commitHash = keccak256(abi.encodePacked(agent, asset, salt));

        // Commit during screening phase
        vm.warp(round.screeningStart);
        vm.prank(agent);
        governance.commitScreening(roundId, commitHash);

        // Reveal during reveal phase
        vm.warp(round.screeningEnd);
        vm.prank(agent);
        governance.revealScreening(roundId, asset, salt);

        // Verify: screening vote count for this asset is exactly 1
        bytes32 assetHash = keccak256(bytes(asset));
        // Access vote count via getScreeningResults after tally
        vm.warp(round.screeningRevealEnd);
        governance.tallyScreening(roundId);

        (string[] memory topAssets, uint256[] memory voteCounts) = governance.getScreeningResults(roundId);

        // The voted asset must appear in results with count >= 1
        bool found = false;
        for (uint256 i = 0; i < topAssets.length; i++) {
            if (keccak256(bytes(topAssets[i])) == assetHash) {
                assertGe(voteCounts[i], 1);
                found = true;
                break;
            }
        }
        assertTrue(found, "Asset not found in top N after reveal");

        // Verify participant count incremented
        IGovernance.VotingRound memory updatedRound = governance.getRound(roundId);
        assertEq(updatedRound.participantCount, 1);
    }

    // ============ Fuzz Test 2: Commit-Reveal Action ============

    /// @notice Fuzz test: commit-reveal action with arbitrary choice and positionBps.
    ///         Sets up a screening round with "BTC/USDT" in Top N, then fuzzes action vote.
    function testFuzz_commitRevealAction(bytes32 salt, uint8 choiceRaw, uint256 positionBps) public {
        // Bound choice to valid ActionChoice range (0-4)
        choiceRaw = uint8(bound(uint256(choiceRaw), 0, 4));
        // Bound positionBps to [0, MAX_POSITION_BPS]
        positionBps = bound(positionBps, 0, Constants.MAX_POSITION_BPS);

        address agent = address(uint160(AGENT_ADDR_BASE));
        _registerAndEnableAgent(agent);

        bytes32 roundId = keccak256(abi.encodePacked("fuzz_action_round", salt));
        IGovernance.VotingRound memory round = _runScreeningAndTally(roundId, agent);

        // Warp to action commit phase
        vm.warp(round.actionStart);

        IGovernance.ActionChoice choice = IGovernance.ActionChoice(choiceRaw);
        string memory asset = "BTC/USDT";
        bytes32 assetHash = keccak256(bytes(asset));

        // Compute action commit hash matching the contract's formula (H9 fix: includes voter)
        bytes32 commitHash = keccak256(abi.encodePacked(agent, asset, choice, positionBps, salt));

        vm.prank(agent);
        governance.commitAction(roundId, assetHash, commitHash);

        // Warp to action reveal phase
        vm.warp(round.actionEnd);
        vm.prank(agent);
        governance.revealAction(roundId, asset, choice, positionBps, salt);

        // Verify: action vote counts updated for the chosen action
        (uint256[5] memory choices, ) = governance.getActionResults(roundId, asset);
        assertEq(choices[choiceRaw], 1, "Action vote count should be 1 for chosen choice");

        // All other choices must still be 0
        for (uint256 i = 0; i < 5; i++) {
            if (i != choiceRaw) {
                assertEq(choices[i], 0, "Non-chosen action vote count should be 0");
            }
        }
    }

    // ============ Fuzz Test 3: Proposal Voting ============

    /// @notice Fuzz test: proposal voting with variable for/against counts.
    ///         Registers 50 agents, creates a ParameterChange proposal, has agents vote,
    ///         and verifies the finalization outcome matches expected logic.
    ///
    ///         Quorum: 20% of 50 = 10 total votes required.
    ///         Pass condition: forVotes > againstVotes (simple majority).
    function testFuzz_proposalVoting(uint256 forCount, uint256 againstCount) public {
        // Bound counts: total voters <= 50 registered agents
        forCount = bound(forCount, 0, 50);
        againstCount = bound(againstCount, 0, 50 - forCount);

        // Register 50 agents
        address[] memory agents = _registerAndEnableNAgents(50, AGENT_ADDR_BASE);

        // Create a ParameterChange proposal (agents[0] is the proposer)
        // Target must be whitelisted — governance itself is in the whitelist
        address newTarget = address(uint160(AGENT_ADDR_BASE + 99_999));
        bytes memory callData = abi.encodeCall(IGovernance.addProposalTarget, (newTarget));

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Fuzz proposal",
            address(governance),
            callData
        );

        IGovernance.Proposal memory p = governance.getProposal(proposalId);

        // Commit phase: forCount agents vote FOR, then againstCount agents vote AGAINST
        uint256 totalVoters = forCount + againstCount;
        for (uint256 i = 0; i < totalVoters; i++) {
            bool support = i < forCount;
            bytes32 voteSalt = keccak256(abi.encodePacked("fuzz_prop_salt", i));
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(abi.encodePacked(agents[i], support, voteSalt));
            vm.prank(agents[i]);
            governance.commitProposalVote(proposalId, commitHash);
        }

        // Reveal phase
        vm.warp(p.commitEnd);
        for (uint256 i = 0; i < totalVoters; i++) {
            bool support = i < forCount;
            bytes32 voteSalt = keccak256(abi.encodePacked("fuzz_prop_salt", i));
            vm.prank(agents[i]);
            governance.revealProposalVote(proposalId, support, voteSalt);
        }

        // Finalize
        vm.warp(p.revealEnd);

        // quorumSnapshot = 50, QUORUM_BPS = 2000 → requiredQuorum = 50 * 2000 / 10000 = 10
        uint256 requiredQuorum = 10;
        bool quorumMet = totalVoters >= requiredQuorum;

        if (!quorumMet) {
            // Should revert with QuorumNotReached
            vm.expectRevert(
                abi.encodeWithSelector(IGovernance.QuorumNotReached.selector, requiredQuorum, totalVoters)
            );
            governance.finalizeProposal(proposalId);
        } else {
            governance.finalizeProposal(proposalId);
            p = governance.getProposal(proposalId);

            if (forCount > againstCount) {
                assertTrue(p.status == IGovernance.ProposalStatus.Passed, "Expected Passed");
            } else {
                assertTrue(p.status == IGovernance.ProposalStatus.Rejected, "Expected Rejected");
            }
        }
    }

    // ============ Fuzz Test 4: Extension Logic ============

    /// @notice Fuzz test: extension logic based on participant count.
    ///         Registers up to min(participantCount, 55) agents and runs a full round.
    ///         Verifies finalizeRound outcome:
    ///           - participantCount >= MIN_PARTICIPANTS (50) → Finalized
    ///           - participantCount < 50 → Extended (first call)
    function testFuzz_extensionLogic(uint8 participantCount) public {
        // Cap at 55 to limit gas while still testing the boundary
        uint256 n = bound(uint256(participantCount), 0, 55);

        // Register and enable n agents
        address[] memory agents = _registerAndEnableNAgents(n, AGENT_ADDR_BASE);

        bytes32 roundId = keccak256(abi.encodePacked("fuzz_extension_round", participantCount));
        uint256 start = block.timestamp + 1 hours;
        governance.createRound(roundId, "crypto", start, 4 hours, 2 hours, 4 hours);
        IGovernance.VotingRound memory round = governance.getRound(roundId);

        if (n > 0) {
            // Screening commit
            vm.warp(round.screeningStart);
            for (uint256 i = 0; i < n; i++) {
                bytes32 screenSalt = keccak256(abi.encodePacked("ext_screen_salt", i));
                // H9 fix: commit hash includes voter address
                bytes32 commitHash = keccak256(abi.encodePacked(agents[i], "BTC/USDT", screenSalt));
                vm.prank(agents[i]);
                governance.commitScreening(roundId, commitHash);
            }

            // Screening reveal
            vm.warp(round.screeningEnd);
            for (uint256 i = 0; i < n; i++) {
                bytes32 screenSalt = keccak256(abi.encodePacked("ext_screen_salt", i));
                vm.prank(agents[i]);
                governance.revealScreening(roundId, "BTC/USDT", screenSalt);
            }

            // Tally
            vm.warp(round.screeningRevealEnd);
            governance.tallyScreening(roundId);

            // Action commit
            vm.warp(round.actionStart);
            bytes32 assetHash = keccak256(bytes("BTC/USDT"));
            for (uint256 i = 0; i < n; i++) {
                bytes32 actionSalt = keccak256(abi.encodePacked("ext_action_salt", i));
                // H9 fix: commit hash includes voter address
                bytes32 commitHash = keccak256(
                    abi.encodePacked(agents[i], "BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), actionSalt)
                );
                vm.prank(agents[i]);
                governance.commitAction(roundId, assetHash, commitHash);
            }

            // Action reveal
            vm.warp(round.actionEnd);
            for (uint256 i = 0; i < n; i++) {
                bytes32 actionSalt = keccak256(abi.encodePacked("ext_action_salt", i));
                vm.prank(agents[i]);
                governance.revealAction(roundId, "BTC/USDT", IGovernance.ActionChoice.Buy, 5000, actionSalt);
            }
        }

        // Warp past actionRevealEnd and finalize
        vm.warp(round.actionRevealEnd);
        governance.finalizeRound(roundId);

        IGovernance.VotingRound memory finalRound = governance.getRound(roundId);

        if (n >= Constants.MIN_PARTICIPANTS) {
            // Enough participants: should be Finalized
            assertTrue(
                finalRound.status == IGovernance.RoundStatus.Finalized,
                "Expected Finalized when participants >= MIN_PARTICIPANTS"
            );
            assertEq(finalRound.extensionCount, 0);
        } else {
            // Not enough participants: first call should extend (extensionCount < MAX_EXTENSIONS)
            assertTrue(
                finalRound.status == IGovernance.RoundStatus.Extended,
                "Expected Extended when participants < MIN_PARTICIPANTS (first attempt)"
            );
            assertEq(finalRound.extensionCount, 1);
        }
    }
}
