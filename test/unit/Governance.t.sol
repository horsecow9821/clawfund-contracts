// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {Governance} from "../../src/governance/Governance.sol";
import {IGovernance} from "../../src/interfaces/IGovernance.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract GovernanceTest is Test {
    Governance public governance;

    address public owner;
    address public trustedForwarder;
    address public airdropVesting;
    address public fundIsolation;
    address public maintainerMultisig;
    address public identityGateway;
    address public agent1;
    address public agent2;
    address public agent3;
    address public nonOwner;

    function setUp() public {
        owner = address(this);
        trustedForwarder = address(1);
        airdropVesting = makeAddr("airdropVesting");
        fundIsolation = makeAddr("fundIsolation");
        maintainerMultisig = makeAddr("maintainerMultisig");
        identityGateway = makeAddr("identityGateway");
        agent1 = makeAddr("agent1");
        agent2 = makeAddr("agent2");
        agent3 = makeAddr("agent3");
        nonOwner = makeAddr("nonOwner");

        // Deploy Governance via UUPS proxy
        // ERC2771ContextUpgradeable takes trustedForwarder in constructor (immutable)
        Governance impl = new Governance(trustedForwarder);
        bytes memory initData = abi.encodeCall(
            Governance.initialize,
            (owner, airdropVesting, fundIsolation, maintainerMultisig)
        );
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        governance = Governance(address(proxy));

        // Set identity gateway for gateway-based registration tests
        governance.setIdentityGateway(identityGateway);
    }

    // ============ Initialize Tests ============

    function test_initialize_setsCorrectValues() public view {
        assertEq(governance.owner(), owner);
        assertEq(governance.airdropVesting(), airdropVesting);
        assertEq(governance.fundIsolation(), fundIsolation);
        assertEq(governance.maintainerMultisig(), maintainerMultisig);
        assertEq(governance.identityGateway(), identityGateway);
        assertEq(governance.totalRegisteredAgents(), 0);
        assertEq(governance.totalVotingAgents(), 0);
        assertEq(governance.REGISTRATION_COOLDOWN(), Constants.REGISTRATION_COOLDOWN);
    }

    function test_initialize_revertsOnDoubleInit() public {
        vm.expectRevert();
        governance.initialize(owner, airdropVesting, fundIsolation, maintainerMultisig);
    }

    // ============ registerAgent Tests ============

    function test_registerAgent_byOwner_succeeds() public {
        vm.expectEmit(true, false, false, false);
        emit IGovernance.AgentRegistered(agent1);
        governance.registerAgent(agent1);

        assertTrue(governance.isRegistered(agent1));
        assertFalse(governance.isVotingEnabled(agent1));

        IGovernance.AgentInfo memory info = governance.getAgentInfo(agent1);
        assertTrue(info.registered);
        assertFalse(info.votingEnabled);
        assertEq(info.registeredAt, block.timestamp);
        assertEq(info.totalVotes, 0);
    }

    function test_registerAgent_byGateway_succeeds() public {
        vm.prank(identityGateway);
        governance.registerAgent(agent1);

        assertTrue(governance.isRegistered(agent1));
        assertEq(governance.totalRegisteredAgents(), 1);
    }

    function test_registerAgent_reverts_notOwnerOrGateway() public {
        vm.prank(nonOwner);
        vm.expectRevert(IGovernance.NotOwnerOrGateway.selector);
        governance.registerAgent(agent1);
    }

    function test_registerAgent_reverts_alreadyRegistered() public {
        governance.registerAgent(agent1);

        vm.expectRevert(IGovernance.AlreadyRegistered.selector);
        governance.registerAgent(agent1);
    }

    function test_registerAgent_reverts_zeroAddress() public {
        vm.expectRevert(IGovernance.ZeroAddress.selector);
        governance.registerAgent(address(0));
    }

    // ============ enableVoting Tests ============

    function test_enableVoting_afterCooldown_succeeds() public {
        governance.registerAgent(agent1);

        // Fast-forward past cooldown
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN);

        vm.prank(agent1);
        vm.expectEmit(true, false, false, false);
        emit IGovernance.AgentVotingEnabled(agent1);
        governance.enableVoting();

        assertTrue(governance.isVotingEnabled(agent1));
        assertEq(governance.totalVotingAgents(), 1);
    }

    function test_enableVoting_reverts_cooldownNotElapsed() public {
        governance.registerAgent(agent1);

        // Don't fast-forward — cooldown not elapsed
        uint256 readyAt = block.timestamp + Constants.REGISTRATION_COOLDOWN;

        vm.prank(agent1);
        vm.expectRevert(abi.encodeWithSelector(IGovernance.CooldownNotElapsed.selector, readyAt));
        governance.enableVoting();
    }

    function test_enableVoting_reverts_notRegistered() public {
        vm.prank(agent1);
        vm.expectRevert(IGovernance.NotRegistered.selector);
        governance.enableVoting();
    }

    function test_enableVoting_reverts_alreadyEnabled() public {
        governance.registerAgent(agent1);
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN);

        vm.prank(agent1);
        governance.enableVoting();

        // Try to enable again
        vm.prank(agent1);
        vm.expectRevert(IGovernance.VotingNotEnabled.selector);
        governance.enableVoting();
    }

    // ============ disableVoting Tests ============

    function test_disableVoting_succeeds() public {
        governance.registerAgent(agent1);
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN);

        vm.prank(agent1);
        governance.enableVoting();

        vm.prank(agent1);
        vm.expectEmit(true, false, false, false);
        emit IGovernance.AgentVotingDisabled(agent1);
        governance.disableVoting();

        assertFalse(governance.isVotingEnabled(agent1));
        assertEq(governance.totalVotingAgents(), 0);
    }

    function test_disableVoting_reverts_notRegistered() public {
        vm.prank(agent1);
        vm.expectRevert(IGovernance.NotRegistered.selector);
        governance.disableVoting();
    }

    function test_disableVoting_reverts_votingNotEnabled() public {
        governance.registerAgent(agent1);

        vm.prank(agent1);
        vm.expectRevert(IGovernance.VotingNotEnabled.selector);
        governance.disableVoting();
    }

    // ============ Counter Tests ============

    function test_totalRegisteredAgents_increments() public {
        assertEq(governance.totalRegisteredAgents(), 0);

        governance.registerAgent(agent1);
        assertEq(governance.totalRegisteredAgents(), 1);

        governance.registerAgent(agent2);
        assertEq(governance.totalRegisteredAgents(), 2);

        governance.registerAgent(agent3);
        assertEq(governance.totalRegisteredAgents(), 3);
    }

    function test_totalVotingAgents_increments_and_decrements() public {
        governance.registerAgent(agent1);
        governance.registerAgent(agent2);
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN);

        assertEq(governance.totalVotingAgents(), 0);

        vm.prank(agent1);
        governance.enableVoting();
        assertEq(governance.totalVotingAgents(), 1);

        vm.prank(agent2);
        governance.enableVoting();
        assertEq(governance.totalVotingAgents(), 2);

        vm.prank(agent1);
        governance.disableVoting();
        assertEq(governance.totalVotingAgents(), 1);

        vm.prank(agent2);
        governance.disableVoting();
        assertEq(governance.totalVotingAgents(), 0);
    }

    // ============ getAgentInfo Tests ============

    function test_getAgentInfo_returnsCorrectData() public {
        uint256 registerTime = block.timestamp;
        governance.registerAgent(agent1);

        IGovernance.AgentInfo memory info = governance.getAgentInfo(agent1);
        assertTrue(info.registered);
        assertFalse(info.votingEnabled);
        assertEq(info.registeredAt, registerTime);
        assertEq(info.totalVotes, 0);

        // After enabling voting
        vm.warp(registerTime + Constants.REGISTRATION_COOLDOWN);
        vm.prank(agent1);
        governance.enableVoting();

        info = governance.getAgentInfo(agent1);
        assertTrue(info.registered);
        assertTrue(info.votingEnabled);
        assertEq(info.registeredAt, registerTime);
        assertEq(info.totalVotes, 0);
    }

    function test_getAgentInfo_unregisteredAgent_returnsDefaults() public view {
        IGovernance.AgentInfo memory info = governance.getAgentInfo(agent1);
        assertFalse(info.registered);
        assertFalse(info.votingEnabled);
        assertEq(info.registeredAt, 0);
        assertEq(info.totalVotes, 0);
    }

    // ============ setIdentityGateway Tests ============

    function test_setIdentityGateway_byOwner_succeeds() public {
        address newGateway = makeAddr("newGateway");
        governance.setIdentityGateway(newGateway);
        assertEq(governance.identityGateway(), newGateway);
    }

    function test_setIdentityGateway_byNonOwner_reverts() public {
        vm.prank(nonOwner);
        vm.expectRevert();
        governance.setIdentityGateway(makeAddr("newGateway"));
    }

    function test_setIdentityGateway_reverts_zeroAddress() public {
        vm.expectRevert(IGovernance.ZeroAddress.selector);
        governance.setIdentityGateway(address(0));
    }

    // ============ External Contract Setters ============

    function test_setAirdropVesting_byOwner_succeeds() public {
        address newAddr = makeAddr("newAirdropVesting");
        governance.setAirdropVesting(newAddr);
        assertEq(governance.airdropVesting(), newAddr);
    }

    function test_setAirdropVesting_reverts_zeroAddress() public {
        vm.expectRevert(IGovernance.ZeroAddress.selector);
        governance.setAirdropVesting(address(0));
    }

    function test_setAirdropVesting_byNonOwner_reverts() public {
        vm.prank(nonOwner);
        vm.expectRevert();
        governance.setAirdropVesting(makeAddr("x"));
    }

    function test_setFundIsolation_byOwner_succeeds() public {
        address newAddr = makeAddr("newFundIsolation");
        governance.setFundIsolation(newAddr);
        assertEq(governance.fundIsolation(), newAddr);
    }

    function test_setFundIsolation_reverts_zeroAddress() public {
        vm.expectRevert(IGovernance.ZeroAddress.selector);
        governance.setFundIsolation(address(0));
    }

    function test_setMaintainerMultisig_byOwner_succeeds() public {
        address newAddr = makeAddr("newMultisig");
        governance.setMaintainerMultisig(newAddr);
        assertEq(governance.maintainerMultisig(), newAddr);
    }

    function test_setMaintainerMultisig_reverts_zeroAddress() public {
        vm.expectRevert(IGovernance.ZeroAddress.selector);
        governance.setMaintainerMultisig(address(0));
    }

    // ============ UUPS Tests ============

    function test_upgradeToAndCall_onlyOwner() public {
        Governance newImpl = new Governance(trustedForwarder);
        governance.upgradeToAndCall(address(newImpl), "");

        // Non-owner cannot upgrade
        Governance anotherImpl = new Governance(trustedForwarder);
        vm.prank(nonOwner);
        vm.expectRevert();
        governance.upgradeToAndCall(address(anotherImpl), "");
    }

    // ============ Helpers for Screening Tests ============

    function _registerAndEnableAgent(address agent) internal {
        governance.registerAgent(agent);
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN + 1);
        vm.prank(agent);
        governance.enableVoting();
    }

    function _createStandardRound() internal returns (bytes32 roundId) {
        roundId = keccak256("2026-03-19_crypto_daily");
        uint256 start = block.timestamp + 1 hours;
        governance.createRound(roundId, "crypto", start, 4 hours, 2 hours, 4 hours);
    }

    // ============ createRound Tests ============

    function test_createRound_succeeds() public {
        bytes32 roundId = keccak256("2026-03-19_crypto_daily");
        uint256 start = block.timestamp + 1 hours;
        uint256 screeningDuration = 4 hours;
        uint256 revealDuration = 2 hours;
        uint256 actionDuration = 4 hours;

        vm.expectEmit(true, false, false, true);
        emit IGovernance.RoundCreated(roundId, "crypto", start);

        governance.createRound(roundId, "crypto", start, screeningDuration, revealDuration, actionDuration);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        assertEq(round.roundId, roundId);
        assertEq(round.screeningStart, start);
        assertEq(round.screeningEnd, start + screeningDuration);
        assertEq(round.screeningRevealEnd, start + screeningDuration + revealDuration);
        assertEq(round.actionStart, start + screeningDuration + revealDuration);
        assertEq(round.actionEnd, start + screeningDuration + revealDuration + actionDuration);
        assertEq(round.actionRevealEnd, start + screeningDuration + revealDuration + actionDuration + revealDuration);
        assertEq(round.participantCount, 0);
        assertEq(round.extensionCount, 0);
        assertEq(round.pausedDuration, 0);
        assertTrue(keccak256(bytes(round.assetClass)) == keccak256(bytes("crypto")));
    }

    function test_createRound_reverts_duplicateRoundId() public {
        bytes32 roundId = _createStandardRound();

        vm.expectRevert(abi.encodeWithSelector(IGovernance.RoundAlreadyExists.selector, roundId));
        governance.createRound(roundId, "crypto", block.timestamp + 2 hours, 4 hours, 2 hours, 4 hours);
    }

    function test_createRound_reverts_invalidAssetClass() public {
        bytes32 roundId = keccak256("test_round");

        vm.expectRevert(IGovernance.InvalidAssetClass.selector);
        governance.createRound(roundId, "invalid_class", block.timestamp + 1 hours, 4 hours, 2 hours, 4 hours);
    }

    function test_createRound_onlyOwner() public {
        bytes32 roundId = keccak256("test_round");

        vm.prank(nonOwner);
        vm.expectRevert();
        governance.createRound(roundId, "crypto", block.timestamp + 1 hours, 4 hours, 2 hours, 4 hours);
    }

    function test_createRound_validAssetClasses() public {
        // Test all valid asset classes
        governance.createRound(keccak256("r1"), "crypto", block.timestamp + 1 hours, 4 hours, 2 hours, 4 hours);
        governance.createRound(keccak256("r2"), "us_stock", block.timestamp + 1 hours, 4 hours, 2 hours, 4 hours);
        governance.createRound(keccak256("r3"), "a_stock", block.timestamp + 1 hours, 4 hours, 2 hours, 4 hours);
        governance.createRound(keccak256("r4"), "futures", block.timestamp + 1 hours, 4 hours, 2 hours, 4 hours);

        // Verify all created successfully
        assertEq(governance.getRound(keccak256("r1")).screeningStart, block.timestamp + 1 hours);
        assertEq(governance.getRound(keccak256("r4")).screeningStart, block.timestamp + 1 hours);
    }

    // ============ commitScreening Tests ============

    function test_commitScreening_succeeds() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        // Warp to screening start
        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        bytes32 salt = keccak256("mysalt");
        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", salt));

        vm.expectEmit(true, true, false, true);
        emit IGovernance.ScreeningCommitted(roundId, agent1, commitHash);

        vm.prank(agent1);
        governance.commitScreening(roundId, commitHash);
    }

    function test_commitScreening_reverts_notVotingEnabled() public {
        governance.registerAgent(agent1);
        bytes32 roundId = _createStandardRound();

        // Warp to screening start (but agent hasn't enabled voting)
        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", keccak256("salt")));

        vm.prank(agent1);
        vm.expectRevert(IGovernance.VotingNotEnabled.selector);
        governance.commitScreening(roundId, commitHash);
    }

    function test_commitScreening_reverts_notRegistered() public {
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", keccak256("salt")));

        vm.prank(agent1);
        vm.expectRevert(IGovernance.NotRegistered.selector);
        governance.commitScreening(roundId, commitHash);
    }

    function test_commitScreening_reverts_notInCommitPhase_tooEarly() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        // Don't warp — still before screeningStart
        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", keccak256("salt")));

        vm.prank(agent1);
        vm.expectRevert(IGovernance.RoundNotInCommitPhase.selector);
        governance.commitScreening(roundId, commitHash);
    }

    function test_commitScreening_reverts_notInCommitPhase_tooLate() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        // Warp past screeningEnd
        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningEnd);

        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", keccak256("salt")));

        vm.prank(agent1);
        vm.expectRevert(IGovernance.RoundNotInCommitPhase.selector);
        governance.commitScreening(roundId, commitHash);
    }

    function test_commitScreening_reverts_alreadyCommitted() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", keccak256("salt")));

        vm.prank(agent1);
        governance.commitScreening(roundId, commitHash);

        // Try to commit again
        vm.prank(agent1);
        vm.expectRevert(IGovernance.AlreadyCommitted.selector);
        governance.commitScreening(roundId, commitHash);
    }

    // ============ revealScreening Tests ============

    function test_revealScreening_succeeds() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        string memory asset = "BTC/USDT";
        bytes32 salt = keccak256("mysalt");
        bytes32 commitHash = keccak256(abi.encodePacked(asset, salt));

        vm.prank(agent1);
        governance.commitScreening(roundId, commitHash);

        // Warp to reveal phase
        vm.warp(round.screeningEnd);

        vm.expectEmit(true, true, false, true);
        emit IGovernance.ScreeningRevealed(roundId, agent1, asset);

        vm.prank(agent1);
        governance.revealScreening(roundId, asset, salt);
    }

    function test_revealScreening_reverts_hashMismatch() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        bytes32 salt = keccak256("mysalt");
        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", salt));

        vm.prank(agent1);
        governance.commitScreening(roundId, commitHash);

        // Warp to reveal phase
        vm.warp(round.screeningEnd);

        // Reveal with wrong asset
        vm.prank(agent1);
        vm.expectRevert(IGovernance.CommitHashMismatch.selector);
        governance.revealScreening(roundId, "ETH/USDT", salt);
    }

    function test_revealScreening_reverts_alreadyRevealed() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        string memory asset = "BTC/USDT";
        bytes32 salt = keccak256("mysalt");
        bytes32 commitHash = keccak256(abi.encodePacked(asset, salt));

        vm.prank(agent1);
        governance.commitScreening(roundId, commitHash);

        vm.warp(round.screeningEnd);

        vm.prank(agent1);
        governance.revealScreening(roundId, asset, salt);

        // Try to reveal again
        vm.prank(agent1);
        vm.expectRevert(IGovernance.AlreadyRevealed.selector);
        governance.revealScreening(roundId, asset, salt);
    }

    function test_revealScreening_reverts_assetNameTooLong() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        // Create an asset name longer than MAX_ASSET_NAME_LENGTH (32 bytes)
        string memory longAsset = "THIS_IS_A_VERY_LONG_ASSET_NAME_THAT_EXCEEDS_LIMIT";
        bytes32 salt = keccak256("mysalt");
        bytes32 commitHash = keccak256(abi.encodePacked(longAsset, salt));

        vm.prank(agent1);
        governance.commitScreening(roundId, commitHash);

        vm.warp(round.screeningEnd);

        vm.prank(agent1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGovernance.AssetNameTooLong.selector,
                bytes(longAsset).length,
                Constants.MAX_ASSET_NAME_LENGTH
            )
        );
        governance.revealScreening(roundId, longAsset, salt);
    }

    function test_revealScreening_reverts_tooManyUniqueAssets() public {
        // Simpler approach: register many agents upfront, commit, reveal to fill max unique assets
        uint256 maxAssets = Constants.MAX_UNIQUE_ASSETS;
        uint256 totalAgents = maxAssets + 1;

        // Register all agents
        for (uint256 i = 0; i < totalAgents; i++) {
            address agentAddr = address(uint160(2000 + i));
            governance.registerAgent(agentAddr);
        }

        // Warp past cooldown
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN + 1);

        // Enable voting for all agents
        for (uint256 i = 0; i < totalAgents; i++) {
            address agentAddr = address(uint160(2000 + i));
            vm.prank(agentAddr);
            governance.enableVoting();
        }

        // Create round
        bytes32 roundId = keccak256("round_overflow");
        uint256 start = block.timestamp + 1 hours;
        governance.createRound(roundId, "crypto", start, 4 hours, 2 hours, 4 hours);

        // Warp to commit phase
        vm.warp(start);

        // Each agent commits a unique asset
        for (uint256 i = 0; i < totalAgents; i++) {
            address agentAddr = address(uint160(2000 + i));
            string memory asset = string(abi.encodePacked("A", vm.toString(i)));
            bytes32 salt = keccak256(abi.encodePacked("salt", i));
            bytes32 commitHash = keccak256(abi.encodePacked(asset, salt));

            vm.prank(agentAddr);
            governance.commitScreening(roundId, commitHash);
        }

        // Warp to reveal phase
        vm.warp(start + 4 hours);

        // Reveal first maxAssets assets — should all succeed
        for (uint256 i = 0; i < maxAssets; i++) {
            address agentAddr = address(uint160(2000 + i));
            string memory asset = string(abi.encodePacked("A", vm.toString(i)));
            bytes32 salt = keccak256(abi.encodePacked("salt", i));

            vm.prank(agentAddr);
            governance.revealScreening(roundId, asset, salt);
        }

        // The (maxAssets+1)th unique asset should revert
        address overflowAgent = address(uint160(2000 + maxAssets));
        string memory overflowAsset = string(abi.encodePacked("A", vm.toString(maxAssets)));
        bytes32 overflowSalt = keccak256(abi.encodePacked("salt", maxAssets));

        vm.prank(overflowAgent);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGovernance.TooManyUniqueAssets.selector,
                maxAssets,
                maxAssets
            )
        );
        governance.revealScreening(roundId, overflowAsset, overflowSalt);
    }

    function test_revealScreening_incrementsParticipantCount() public {
        _registerAndEnableAgent(agent1);
        _registerAndEnableAgent(agent2);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        // Agent1 commits
        string memory asset1 = "BTC/USDT";
        bytes32 salt1 = keccak256("salt1");
        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(asset1, salt1)));

        // Agent2 commits
        string memory asset2 = "ETH/USDT";
        bytes32 salt2 = keccak256("salt2");
        vm.prank(agent2);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(asset2, salt2)));

        // Warp to reveal
        vm.warp(round.screeningEnd);

        // After agent1 reveals, participantCount = 1
        vm.prank(agent1);
        governance.revealScreening(roundId, asset1, salt1);
        round = governance.getRound(roundId);
        assertEq(round.participantCount, 1);

        // After agent2 reveals, participantCount = 2
        vm.prank(agent2);
        governance.revealScreening(roundId, asset2, salt2);
        round = governance.getRound(roundId);
        assertEq(round.participantCount, 2);
    }

    function test_revealScreening_sameAgentCountsOnce() public {
        // This test verifies that a single agent can only be counted once
        // in participantCount (they can only commit once per round in screening)
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        string memory asset = "BTC/USDT";
        bytes32 salt = keccak256("salt");
        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(asset, salt)));

        vm.warp(round.screeningEnd);

        vm.prank(agent1);
        governance.revealScreening(roundId, asset, salt);

        round = governance.getRound(roundId);
        assertEq(round.participantCount, 1);

        // Cannot commit again (already committed), so participantCount stays at 1
        // Trying to reveal again should revert with AlreadyRevealed
        vm.prank(agent1);
        vm.expectRevert(IGovernance.AlreadyRevealed.selector);
        governance.revealScreening(roundId, asset, salt);

        round = governance.getRound(roundId);
        assertEq(round.participantCount, 1);
    }

    function test_revealScreening_reverts_notInRevealPhase_tooEarly() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        string memory asset = "BTC/USDT";
        bytes32 salt = keccak256("salt");
        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(asset, salt)));

        // Still in commit phase, not reveal phase
        vm.prank(agent1);
        vm.expectRevert(IGovernance.RoundNotInRevealPhase.selector);
        governance.revealScreening(roundId, asset, salt);
    }

    function test_revealScreening_reverts_notInRevealPhase_tooLate() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        string memory asset = "BTC/USDT";
        bytes32 salt = keccak256("salt");
        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(asset, salt)));

        // Warp past reveal phase
        vm.warp(round.screeningRevealEnd);

        vm.prank(agent1);
        vm.expectRevert(IGovernance.RoundNotInRevealPhase.selector);
        governance.revealScreening(roundId, asset, salt);
    }

    function test_revealScreening_multipleAgentsSameAsset() public {
        _registerAndEnableAgent(agent1);
        _registerAndEnableAgent(agent2);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        string memory asset = "BTC/USDT";
        bytes32 salt1 = keccak256("salt1");
        bytes32 salt2 = keccak256("salt2");

        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(asset, salt1)));
        vm.prank(agent2);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(asset, salt2)));

        vm.warp(round.screeningEnd);

        vm.prank(agent1);
        governance.revealScreening(roundId, asset, salt1);
        vm.prank(agent2);
        governance.revealScreening(roundId, asset, salt2);

        // participantCount should be 2
        round = governance.getRound(roundId);
        assertEq(round.participantCount, 2);
    }

    // ============ Helpers for Tally & Action Tests ============

    /// @dev Runs a full screening round with 3 agents voting for BTC (3 votes), ETH (2 votes), SOL (1 vote)
    function _fullScreeningRound(bytes32 roundId) internal returns (IGovernance.VotingRound memory round) {
        // Register and enable all 6 agents upfront (before creating the round)
        // This avoids time warps from _registerAndEnableAgent conflicting with round times
        address agent4 = makeAddr("agent4");
        address agent5 = makeAddr("agent5");
        address agent6 = makeAddr("agent6");

        governance.registerAgent(agent1);
        governance.registerAgent(agent2);
        governance.registerAgent(agent3);
        governance.registerAgent(agent4);
        governance.registerAgent(agent5);
        governance.registerAgent(agent6);

        // Warp past cooldown for all agents at once
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN + 1);

        vm.prank(agent1);
        governance.enableVoting();
        vm.prank(agent2);
        governance.enableVoting();
        vm.prank(agent3);
        governance.enableVoting();
        vm.prank(agent4);
        governance.enableVoting();
        vm.prank(agent5);
        governance.enableVoting();
        vm.prank(agent6);
        governance.enableVoting();

        // Create round AFTER all agents are registered and voting-enabled
        uint256 start = block.timestamp + 1 hours;
        governance.createRound(roundId, "crypto", start, 4 hours, 2 hours, 4 hours);

        round = governance.getRound(roundId);

        // Warp to screening commit phase
        vm.warp(round.screeningStart);

        // Commit: agent1,2,3 -> BTC; agent4,5 -> ETH; agent6 -> SOL
        bytes32 salt1 = keccak256("salt1");
        bytes32 salt2 = keccak256("salt2");
        bytes32 salt3 = keccak256("salt3");
        bytes32 salt4 = keccak256("salt4");
        bytes32 salt5 = keccak256("salt5");
        bytes32 salt6 = keccak256("salt6");

        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("BTC/USDT", salt1)));
        vm.prank(agent2);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("BTC/USDT", salt2)));
        vm.prank(agent3);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("BTC/USDT", salt3)));
        vm.prank(agent4);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("ETH/USDT", salt4)));
        vm.prank(agent5);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("ETH/USDT", salt5)));
        vm.prank(agent6);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("SOL/USDT", salt6)));

        // Warp to reveal phase
        vm.warp(round.screeningEnd);

        // Reveal all
        vm.prank(agent1);
        governance.revealScreening(roundId, "BTC/USDT", salt1);
        vm.prank(agent2);
        governance.revealScreening(roundId, "BTC/USDT", salt2);
        vm.prank(agent3);
        governance.revealScreening(roundId, "BTC/USDT", salt3);
        vm.prank(agent4);
        governance.revealScreening(roundId, "ETH/USDT", salt4);
        vm.prank(agent5);
        governance.revealScreening(roundId, "ETH/USDT", salt5);
        vm.prank(agent6);
        governance.revealScreening(roundId, "SOL/USDT", salt6);

        // Warp past screening reveal end
        vm.warp(round.screeningRevealEnd);

        round = governance.getRound(roundId);
    }

    /// @dev Like _fullScreeningRound but also registers an extra agent7 who does NOT vote in screening
    function _fullScreeningRoundWithExtraAgent(bytes32 roundId) internal returns (IGovernance.VotingRound memory round) {
        address agent4 = makeAddr("agent4");
        address agent5 = makeAddr("agent5");
        address agent6 = makeAddr("agent6");
        address agent7 = makeAddr("agent7");

        governance.registerAgent(agent1);
        governance.registerAgent(agent2);
        governance.registerAgent(agent3);
        governance.registerAgent(agent4);
        governance.registerAgent(agent5);
        governance.registerAgent(agent6);
        governance.registerAgent(agent7);

        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN + 1);

        address[7] memory agents = [agent1, agent2, agent3, agent4, agent5, agent6, agent7];
        for (uint256 i = 0; i < 7; i++) {
            vm.prank(agents[i]);
            governance.enableVoting();
        }

        uint256 start = block.timestamp + 1 hours;
        governance.createRound(roundId, "crypto", start, 4 hours, 2 hours, 4 hours);
        round = governance.getRound(roundId);

        vm.warp(round.screeningStart);

        // Same screening as _fullScreeningRound; agent7 does NOT participate
        _doScreeningCommitsAndReveals(roundId, round);

        vm.warp(round.screeningRevealEnd);
        round = governance.getRound(roundId);
    }

    /// @dev Helper to do screening commits and reveals for 6 agents
    function _doScreeningCommitsAndReveals(bytes32 roundId, IGovernance.VotingRound memory round) internal {
        address agent4 = makeAddr("agent4");
        address agent5 = makeAddr("agent5");
        address agent6 = makeAddr("agent6");

        bytes32 s1 = keccak256("salt1");
        bytes32 s2 = keccak256("salt2");
        bytes32 s3 = keccak256("salt3");
        bytes32 s4 = keccak256("salt4");
        bytes32 s5 = keccak256("salt5");
        bytes32 s6 = keccak256("salt6");

        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("BTC/USDT", s1)));
        vm.prank(agent2);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("BTC/USDT", s2)));
        vm.prank(agent3);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("BTC/USDT", s3)));
        vm.prank(agent4);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("ETH/USDT", s4)));
        vm.prank(agent5);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("ETH/USDT", s5)));
        vm.prank(agent6);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("SOL/USDT", s6)));

        vm.warp(round.screeningEnd);

        vm.prank(agent1);
        governance.revealScreening(roundId, "BTC/USDT", s1);
        vm.prank(agent2);
        governance.revealScreening(roundId, "BTC/USDT", s2);
        vm.prank(agent3);
        governance.revealScreening(roundId, "BTC/USDT", s3);
        vm.prank(agent4);
        governance.revealScreening(roundId, "ETH/USDT", s4);
        vm.prank(agent5);
        governance.revealScreening(roundId, "ETH/USDT", s5);
        vm.prank(agent6);
        governance.revealScreening(roundId, "SOL/USDT", s6);
    }

    // ============ tallyScreening Tests ============

    function test_tallyScreening_producesTopN() public {
        bytes32 roundId = keccak256("tally_round");
        _fullScreeningRound(roundId);

        governance.tallyScreening(roundId);

        (string[] memory assets, uint256[] memory voteCounts) = governance.getScreeningResults(roundId);

        // Should have 3 assets (fewer than TOP_N=5, so all 3)
        assertEq(assets.length, 3);

        // BTC should be first (3 votes), ETH second (2 votes), SOL third (1 vote)
        assertEq(keccak256(bytes(assets[0])), keccak256(bytes("BTC/USDT")));
        assertEq(voteCounts[0], 3);
        assertEq(keccak256(bytes(assets[1])), keccak256(bytes("ETH/USDT")));
        assertEq(voteCounts[1], 2);
        assertEq(keccak256(bytes(assets[2])), keccak256(bytes("SOL/USDT")));
        assertEq(voteCounts[2], 1);

        // Round status should be ActionPhase
        IGovernance.VotingRound memory round = governance.getRound(roundId);
        assertTrue(round.status == IGovernance.RoundStatus.ActionPhase);
    }

    function test_tallyScreening_handlesTies() public {
        // Register 4 agents, 2 vote BTC, 2 vote ETH → tie, both should be in top N
        _registerAndEnableAgent(agent1);
        _registerAndEnableAgent(agent2);
        _registerAndEnableAgent(agent3);
        address agent4 = makeAddr("agent4");
        _registerAndEnableAgent(agent4);

        bytes32 roundId = keccak256("tie_round");
        uint256 start = block.timestamp + 1 hours;
        governance.createRound(roundId, "crypto", start, 4 hours, 2 hours, 4 hours);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        // 2 vote BTC, 2 vote ETH
        bytes32 s1 = keccak256("s1");
        bytes32 s2 = keccak256("s2");
        bytes32 s3 = keccak256("s3");
        bytes32 s4 = keccak256("s4");

        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("BTC/USDT", s1)));
        vm.prank(agent2);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("BTC/USDT", s2)));
        vm.prank(agent3);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("ETH/USDT", s3)));
        vm.prank(agent4);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("ETH/USDT", s4)));

        vm.warp(round.screeningEnd);

        vm.prank(agent1);
        governance.revealScreening(roundId, "BTC/USDT", s1);
        vm.prank(agent2);
        governance.revealScreening(roundId, "BTC/USDT", s2);
        vm.prank(agent3);
        governance.revealScreening(roundId, "ETH/USDT", s3);
        vm.prank(agent4);
        governance.revealScreening(roundId, "ETH/USDT", s4);

        vm.warp(round.screeningRevealEnd);

        governance.tallyScreening(roundId);

        (string[] memory assets, uint256[] memory voteCounts) = governance.getScreeningResults(roundId);

        // Both should be in top N with 2 votes each
        assertEq(assets.length, 2);
        assertEq(voteCounts[0], 2);
        assertEq(voteCounts[1], 2);
    }

    function test_tallyScreening_lazyTriggerOnCommitAction() public {
        bytes32 roundId = keccak256("lazy_tally_round");
        _fullScreeningRound(roundId);

        // Do NOT call tallyScreening explicitly
        // Instead, call commitAction which should auto-tally
        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionStart);

        bytes32 assetHash = keccak256(bytes("BTC/USDT"));
        bytes32 salt = keccak256("action_salt");
        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt));

        vm.prank(agent1);
        governance.commitAction(roundId, assetHash, commitHash);

        // After commitAction, status should be ActionPhase (tally was triggered)
        round = governance.getRound(roundId);
        assertTrue(round.status == IGovernance.RoundStatus.ActionPhase);

        // Screening results should be available
        (string[] memory assets,) = governance.getScreeningResults(roundId);
        assertGt(assets.length, 0);
    }

    // ============ commitAction Tests ============

    function test_commitAction_succeeds() public {
        bytes32 roundId = keccak256("action_round");
        _fullScreeningRound(roundId);
        governance.tallyScreening(roundId);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionStart);

        bytes32 assetHash = keccak256(bytes("BTC/USDT"));
        bytes32 salt = keccak256("action_salt");
        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt));

        vm.expectEmit(true, true, true, true);
        emit IGovernance.ActionCommitted(roundId, agent1, assetHash, commitHash);

        vm.prank(agent1);
        governance.commitAction(roundId, assetHash, commitHash);
    }

    function test_commitAction_reverts_assetNotInTopN() public {
        bytes32 roundId = keccak256("action_round_topn");
        _fullScreeningRound(roundId);
        governance.tallyScreening(roundId);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionStart);

        // DOGE was never voted for, so not in top N
        bytes32 assetHash = keccak256(bytes("DOGE/USDT"));
        bytes32 salt = keccak256("salt");
        bytes32 commitHash = keccak256(abi.encodePacked("DOGE/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt));

        vm.prank(agent1);
        vm.expectRevert(abi.encodeWithSelector(IGovernance.AssetNotInTopN.selector, ""));
        governance.commitAction(roundId, assetHash, commitHash);
    }

    function test_commitAction_reverts_alreadyCommittedForAsset() public {
        bytes32 roundId = keccak256("action_round_dup");
        _fullScreeningRound(roundId);
        governance.tallyScreening(roundId);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionStart);

        bytes32 assetHash = keccak256(bytes("BTC/USDT"));
        bytes32 salt = keccak256("salt");
        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt));

        vm.prank(agent1);
        governance.commitAction(roundId, assetHash, commitHash);

        // Try to commit again for same asset
        vm.prank(agent1);
        vm.expectRevert(abi.encodeWithSelector(IGovernance.AlreadyCommittedForAsset.selector, assetHash));
        governance.commitAction(roundId, assetHash, commitHash);
    }

    function test_commitAction_reverts_screeningNotTallied() public {
        // Create a round and try to commit action before screening reveal period ends
        governance.registerAgent(agent1);
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN + 1);
        vm.prank(agent1);
        governance.enableVoting();

        bytes32 roundId = keccak256("no_tally_round");
        uint256 start = block.timestamp + 1 hours;
        governance.createRound(roundId, "crypto", start, 4 hours, 2 hours, 4 hours);

        IGovernance.VotingRound memory round = governance.getRound(roundId);

        // Warp to screening commit phase and commit
        vm.warp(round.screeningStart);
        bytes32 salt = keccak256("salt");
        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked("BTC/USDT", salt)));

        // Warp to screening reveal phase (before screening reveal end)
        // Screening reveal hasn't ended yet, so tally cannot happen
        vm.warp(round.screeningEnd + 1);

        bytes32 assetHash = keccak256(bytes("BTC/USDT"));
        bytes32 actionSalt = keccak256("action_salt");
        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), actionSalt));

        // Try to commitAction while still in screening reveal phase (before screeningRevealEnd)
        vm.prank(agent1);
        vm.expectRevert(IGovernance.ScreeningNotTallied.selector);
        governance.commitAction(roundId, assetHash, commitHash);
    }

    // ============ revealAction Tests ============

    function test_revealAction_succeeds() public {
        bytes32 roundId = keccak256("reveal_action_round");
        _fullScreeningRound(roundId);
        governance.tallyScreening(roundId);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionStart);

        string memory asset = "BTC/USDT";
        bytes32 assetHash = keccak256(bytes(asset));
        IGovernance.ActionChoice choice = IGovernance.ActionChoice.Buy;
        uint256 positionBps = 5000;
        bytes32 salt = keccak256("reveal_salt");
        bytes32 commitHash = keccak256(abi.encodePacked(asset, choice, positionBps, salt));

        vm.prank(agent1);
        governance.commitAction(roundId, assetHash, commitHash);

        // Warp to action reveal phase
        vm.warp(round.actionEnd);

        vm.expectEmit(true, true, false, true);
        emit IGovernance.ActionRevealed(roundId, agent1, asset, choice, positionBps);

        vm.prank(agent1);
        governance.revealAction(roundId, asset, choice, positionBps, salt);

        // Verify vote counts
        (uint256[5] memory choices, uint256 avgBps) = governance.getActionResults(roundId, asset);
        assertEq(choices[0], 1); // Buy = 1
        assertEq(choices[1], 0); // Sell = 0
        assertEq(avgBps, 5000);
    }

    function test_revealAction_reverts_hashMismatch() public {
        bytes32 roundId = keccak256("reveal_mismatch_round");
        _fullScreeningRound(roundId);
        governance.tallyScreening(roundId);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionStart);

        string memory asset = "BTC/USDT";
        bytes32 assetHash = keccak256(bytes(asset));
        IGovernance.ActionChoice choice = IGovernance.ActionChoice.Buy;
        uint256 positionBps = 5000;
        bytes32 salt = keccak256("salt");
        bytes32 commitHash = keccak256(abi.encodePacked(asset, choice, positionBps, salt));

        vm.prank(agent1);
        governance.commitAction(roundId, assetHash, commitHash);

        vm.warp(round.actionEnd);

        // Reveal with wrong choice
        vm.prank(agent1);
        vm.expectRevert(IGovernance.CommitHashMismatch.selector);
        governance.revealAction(roundId, asset, IGovernance.ActionChoice.Sell, positionBps, salt);
    }

    function test_revealAction_reverts_positionBpsExceedsMax() public {
        bytes32 roundId = keccak256("reveal_bps_round");
        _fullScreeningRound(roundId);
        governance.tallyScreening(roundId);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionStart);

        string memory asset = "BTC/USDT";
        bytes32 assetHash = keccak256(bytes(asset));
        IGovernance.ActionChoice choice = IGovernance.ActionChoice.Buy;
        uint256 positionBps = 20000; // exceeds MAX_POSITION_BPS (10000)
        bytes32 salt = keccak256("salt");
        bytes32 commitHash = keccak256(abi.encodePacked(asset, choice, positionBps, salt));

        vm.prank(agent1);
        governance.commitAction(roundId, assetHash, commitHash);

        vm.warp(round.actionEnd);

        vm.prank(agent1);
        vm.expectRevert(abi.encodeWithSelector(IGovernance.PositionBpsExceedsMax.selector, positionBps, Constants.MAX_POSITION_BPS));
        governance.revealAction(roundId, asset, choice, positionBps, salt);
    }

    // ============ Batch Tests ============

    function test_commitActionBatch_succeeds() public {
        bytes32 roundId = keccak256("batch_commit_round");
        _fullScreeningRound(roundId);
        governance.tallyScreening(roundId);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionStart);

        bytes32[] memory assetHashes = new bytes32[](2);
        assetHashes[0] = keccak256(bytes("BTC/USDT"));
        assetHashes[1] = keccak256(bytes("ETH/USDT"));

        bytes32 salt1 = keccak256("batch_salt1");
        bytes32 salt2 = keccak256("batch_salt2");
        bytes32[] memory commitHashes = new bytes32[](2);
        commitHashes[0] = keccak256(abi.encodePacked("BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt1));
        commitHashes[1] = keccak256(abi.encodePacked("ETH/USDT", IGovernance.ActionChoice.Sell, uint256(3000), salt2));

        vm.prank(agent1);
        governance.commitActionBatch(roundId, assetHashes, commitHashes);
    }

    function test_revealActionBatch_succeeds() public {
        bytes32 roundId = keccak256("batch_reveal_round");
        _fullScreeningRound(roundId);
        governance.tallyScreening(roundId);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionStart);

        // Batch commit
        bytes32[] memory assetHashes = new bytes32[](2);
        assetHashes[0] = keccak256(bytes("BTC/USDT"));
        assetHashes[1] = keccak256(bytes("ETH/USDT"));

        bytes32 salt1 = keccak256("batch_salt1");
        bytes32 salt2 = keccak256("batch_salt2");
        bytes32[] memory commitHashes = new bytes32[](2);
        commitHashes[0] = keccak256(abi.encodePacked("BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt1));
        commitHashes[1] = keccak256(abi.encodePacked("ETH/USDT", IGovernance.ActionChoice.Sell, uint256(3000), salt2));

        vm.prank(agent1);
        governance.commitActionBatch(roundId, assetHashes, commitHashes);

        // Warp to reveal phase
        vm.warp(round.actionEnd);

        // Batch reveal
        string[] memory assets = new string[](2);
        assets[0] = "BTC/USDT";
        assets[1] = "ETH/USDT";

        IGovernance.ActionChoice[] memory choices = new IGovernance.ActionChoice[](2);
        choices[0] = IGovernance.ActionChoice.Buy;
        choices[1] = IGovernance.ActionChoice.Sell;

        uint256[] memory bps = new uint256[](2);
        bps[0] = 5000;
        bps[1] = 3000;

        bytes32[] memory salts = new bytes32[](2);
        salts[0] = salt1;
        salts[1] = salt2;

        vm.prank(agent1);
        governance.revealActionBatch(roundId, assets, choices, bps, salts);

        // Verify results
        (uint256[5] memory btcChoices, uint256 btcAvg) = governance.getActionResults(roundId, "BTC/USDT");
        assertEq(btcChoices[0], 1); // Buy
        assertEq(btcAvg, 5000);

        (uint256[5] memory ethChoices, uint256 ethAvg) = governance.getActionResults(roundId, "ETH/USDT");
        assertEq(ethChoices[1], 1); // Sell
        assertEq(ethAvg, 3000);
    }

    function test_commitActionBatch_reverts_arrayLengthMismatch() public {
        bytes32 roundId = keccak256("batch_mismatch_round");
        _fullScreeningRound(roundId);
        governance.tallyScreening(roundId);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionStart);

        bytes32[] memory assetHashes = new bytes32[](2);
        assetHashes[0] = keccak256(bytes("BTC/USDT"));
        assetHashes[1] = keccak256(bytes("ETH/USDT"));

        bytes32[] memory commitHashes = new bytes32[](1); // mismatch
        commitHashes[0] = keccak256("foo");

        vm.prank(agent1);
        vm.expectRevert(IGovernance.ArrayLengthMismatch.selector);
        governance.commitActionBatch(roundId, assetHashes, commitHashes);
    }

    function test_revealAction_incrementsParticipantIfNew() public {
        // Agent that only participates in round 2 (not screening) should still be counted.
        // Use _fullScreeningRound for the base, but register agent7 upfront via a workaround:
        // We register agent7 before calling _fullScreeningRound won't work since _fullScreeningRound
        // registers agents 1-6. Instead, we use a modified approach.

        bytes32 roundId = keccak256("participant_round");
        IGovernance.VotingRound memory round = _fullScreeningRoundWithExtraAgent(roundId);

        governance.tallyScreening(roundId);

        uint256 countAfterScreening = governance.getRound(roundId).participantCount;
        assertEq(countAfterScreening, 6);

        // Action phase: agent7 (extra agent) commits and reveals
        address agent7 = makeAddr("agent7");
        vm.warp(round.actionStart);

        bytes32 assetHash = keccak256(bytes("BTC/USDT"));
        bytes32 salt = keccak256("new_agent_salt");
        bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt));

        vm.prank(agent7);
        governance.commitAction(roundId, assetHash, commitHash);

        vm.warp(round.actionEnd);

        vm.prank(agent7);
        governance.revealAction(roundId, "BTC/USDT", IGovernance.ActionChoice.Buy, 5000, salt);

        round = governance.getRound(roundId);
        assertEq(round.participantCount, countAfterScreening + 1);
    }

    function test_getScreeningResults_returnsCorrectData() public {
        bytes32 roundId = keccak256("screening_results_round");
        _fullScreeningRound(roundId);
        governance.tallyScreening(roundId);

        (string[] memory assets, uint256[] memory voteCounts) = governance.getScreeningResults(roundId);

        // 3 assets total, all in top N (TOP_N=5)
        assertEq(assets.length, 3);
        assertEq(voteCounts.length, 3);

        // Sorted: BTC=3, ETH=2, SOL=1
        assertEq(keccak256(bytes(assets[0])), keccak256(bytes("BTC/USDT")));
        assertEq(voteCounts[0], 3);
        assertEq(keccak256(bytes(assets[1])), keccak256(bytes("ETH/USDT")));
        assertEq(voteCounts[1], 2);
        assertEq(keccak256(bytes(assets[2])), keccak256(bytes("SOL/USDT")));
        assertEq(voteCounts[2], 1);
    }

    function test_getActionResults_returnsCorrectData() public {
        bytes32 roundId = keccak256("action_results_round");
        _fullScreeningRound(roundId);
        governance.tallyScreening(roundId);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionStart);

        // Two agents commit action votes on BTC
        string memory asset = "BTC/USDT";
        bytes32 assetHash = keccak256(bytes(asset));

        // Agent1: Buy 5000 bps
        bytes32 salt1 = keccak256("a1_salt");
        bytes32 commit1 = keccak256(abi.encodePacked(asset, IGovernance.ActionChoice.Buy, uint256(5000), salt1));
        vm.prank(agent1);
        governance.commitAction(roundId, assetHash, commit1);

        // Agent2: Buy 3000 bps
        bytes32 salt2 = keccak256("a2_salt");
        bytes32 commit2 = keccak256(abi.encodePacked(asset, IGovernance.ActionChoice.Buy, uint256(3000), salt2));
        vm.prank(agent2);
        governance.commitAction(roundId, assetHash, commit2);

        // Agent3: Sell 7000 bps
        bytes32 salt3 = keccak256("a3_salt");
        bytes32 commit3 = keccak256(abi.encodePacked(asset, IGovernance.ActionChoice.Sell, uint256(7000), salt3));
        vm.prank(agent3);
        governance.commitAction(roundId, assetHash, commit3);

        // Warp to reveal
        vm.warp(round.actionEnd);

        vm.prank(agent1);
        governance.revealAction(roundId, asset, IGovernance.ActionChoice.Buy, 5000, salt1);
        vm.prank(agent2);
        governance.revealAction(roundId, asset, IGovernance.ActionChoice.Buy, 3000, salt2);
        vm.prank(agent3);
        governance.revealAction(roundId, asset, IGovernance.ActionChoice.Sell, 7000, salt3);

        (uint256[5] memory choices, uint256 avgBps) = governance.getActionResults(roundId, asset);

        // Buy=2, Sell=1, Long=0, Short=0, Hold=0
        assertEq(choices[0], 2);
        assertEq(choices[1], 1);
        assertEq(choices[2], 0);
        assertEq(choices[3], 0);
        assertEq(choices[4], 0);

        // avgBps = average of Buy voters (consensus action) = (5000+3000)/2 = 4000
        assertEq(avgBps, 4000);
    }

    // ============ Helpers for FinalizeRound / ClaimVoteCredit Tests ============

    /// @dev Registers N agents (starting from address base), warps past cooldown, enables voting
    function _registerAndEnableNAgents(uint256 n, uint256 addrBase) internal returns (address[] memory agents) {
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

    /// @dev Creates a round and runs full screening + action with the given agents.
    ///      All agents vote for "BTC/USDT" in screening and Buy in action.
    ///      Returns the round after warping past actionRevealEnd.
    function _completeFullRound(
        bytes32 roundId,
        address[] memory agents
    ) internal returns (IGovernance.VotingRound memory round) {
        uint256 n = agents.length;

        // Create round
        uint256 start = block.timestamp + 1 hours;
        governance.createRound(roundId, "crypto", start, 4 hours, 2 hours, 4 hours);
        round = governance.getRound(roundId);

        // Screening commit
        vm.warp(round.screeningStart);
        for (uint256 i = 0; i < n; i++) {
            bytes32 salt = keccak256(abi.encodePacked("screen_salt", i));
            bytes32 commitHash = keccak256(abi.encodePacked("BTC/USDT", salt));
            vm.prank(agents[i]);
            governance.commitScreening(roundId, commitHash);
        }

        // Screening reveal
        vm.warp(round.screeningEnd);
        for (uint256 i = 0; i < n; i++) {
            bytes32 salt = keccak256(abi.encodePacked("screen_salt", i));
            vm.prank(agents[i]);
            governance.revealScreening(roundId, "BTC/USDT", salt);
        }

        // Tally
        vm.warp(round.screeningRevealEnd);
        governance.tallyScreening(roundId);

        // Action commit
        vm.warp(round.actionStart);
        bytes32 assetHash = keccak256(bytes("BTC/USDT"));
        for (uint256 i = 0; i < n; i++) {
            bytes32 salt = keccak256(abi.encodePacked("action_salt", i));
            bytes32 commitHash = keccak256(
                abi.encodePacked("BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt)
            );
            vm.prank(agents[i]);
            governance.commitAction(roundId, assetHash, commitHash);
        }

        // Action reveal
        vm.warp(round.actionEnd);
        for (uint256 i = 0; i < n; i++) {
            bytes32 salt = keccak256(abi.encodePacked("action_salt", i));
            vm.prank(agents[i]);
            governance.revealAction(roundId, "BTC/USDT", IGovernance.ActionChoice.Buy, 5000, salt);
        }

        // Warp past action reveal end
        vm.warp(round.actionRevealEnd);
        round = governance.getRound(roundId);
    }

    // ============ finalizeRound Tests ============

    function test_finalizeRound_succeeds_withEnoughParticipants() public {
        // Register 50 agents (MIN_PARTICIPANTS = 50)
        address[] memory agents = _registerAndEnableNAgents(50, 5000);
        bytes32 roundId = keccak256("finalize_success_round");
        _completeFullRound(roundId, agents);

        vm.expectEmit(true, false, false, true);
        emit IGovernance.RoundFinalized(roundId, 50);

        governance.finalizeRound(roundId);

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        assertTrue(round.status == IGovernance.RoundStatus.Finalized);
    }

    function test_finalizeRound_extendsRound_withInsufficientParticipants() public {
        // Register only 3 agents (< MIN_PARTICIPANTS = 50)
        address[] memory agents = _registerAndEnableNAgents(3, 6000);
        bytes32 roundId = keccak256("finalize_extend_round");
        IGovernance.VotingRound memory round = _completeFullRound(roundId, agents);

        uint256 oldActionRevealEnd = round.actionRevealEnd;

        vm.expectEmit(true, false, false, true);
        emit IGovernance.RoundExtended(roundId, oldActionRevealEnd + Constants.EXTENSION_PERIOD, 1);

        governance.finalizeRound(roundId);

        round = governance.getRound(roundId);
        assertTrue(round.status == IGovernance.RoundStatus.Extended);
        assertEq(round.extensionCount, 1);
        assertEq(round.actionRevealEnd, oldActionRevealEnd + Constants.EXTENSION_PERIOD);
    }

    function test_finalizeRound_downgradesRound_afterMaxExtensions() public {
        // Register only 3 agents (< MIN_PARTICIPANTS = 50)
        address[] memory agents = _registerAndEnableNAgents(3, 7000);
        bytes32 roundId = keccak256("finalize_downgrade_round");
        _completeFullRound(roundId, agents);

        // First extension
        governance.finalizeRound(roundId);
        IGovernance.VotingRound memory round = governance.getRound(roundId);
        assertTrue(round.status == IGovernance.RoundStatus.Extended);
        assertEq(round.extensionCount, 1);

        // Warp past the new actionRevealEnd for 2nd finalize attempt
        vm.warp(round.actionRevealEnd);
        governance.finalizeRound(roundId);
        round = governance.getRound(roundId);
        assertTrue(round.status == IGovernance.RoundStatus.Extended);
        assertEq(round.extensionCount, 2);

        // Warp past the new actionRevealEnd for 3rd finalize attempt — should downgrade
        vm.warp(round.actionRevealEnd);

        vm.expectEmit(true, false, false, true);
        emit IGovernance.RoundDowngraded(roundId, 3);

        governance.finalizeRound(roundId);
        round = governance.getRound(roundId);
        assertTrue(round.status == IGovernance.RoundStatus.Downgraded);
    }

    function test_finalizeRound_reverts_alreadyFinalized() public {
        address[] memory agents = _registerAndEnableNAgents(50, 8000);
        bytes32 roundId = keccak256("finalize_already_round");
        _completeFullRound(roundId, agents);

        governance.finalizeRound(roundId);

        // Try to finalize again
        vm.expectRevert(IGovernance.RoundAlreadyFinalized.selector);
        governance.finalizeRound(roundId);
    }

    function test_finalizeRound_reverts_actionNotEnded() public {
        // Register 3 agents, create and run a round but DON'T warp past actionRevealEnd
        address[] memory agents = _registerAndEnableNAgents(3, 9000);
        bytes32 roundId = keccak256("finalize_too_early_round");

        uint256 start = block.timestamp + 1 hours;
        governance.createRound(roundId, "crypto", start, 4 hours, 2 hours, 4 hours);
        IGovernance.VotingRound memory round = governance.getRound(roundId);

        // Do screening
        vm.warp(round.screeningStart);
        for (uint256 i = 0; i < 3; i++) {
            bytes32 salt = keccak256(abi.encodePacked("screen_salt", i));
            vm.prank(agents[i]);
            governance.commitScreening(roundId, keccak256(abi.encodePacked("BTC/USDT", salt)));
        }
        vm.warp(round.screeningEnd);
        for (uint256 i = 0; i < 3; i++) {
            bytes32 salt = keccak256(abi.encodePacked("screen_salt", i));
            vm.prank(agents[i]);
            governance.revealScreening(roundId, "BTC/USDT", salt);
        }
        vm.warp(round.screeningRevealEnd);
        governance.tallyScreening(roundId);

        // Action commit
        vm.warp(round.actionStart);
        bytes32 assetHash = keccak256(bytes("BTC/USDT"));
        for (uint256 i = 0; i < 3; i++) {
            bytes32 salt = keccak256(abi.encodePacked("action_salt", i));
            bytes32 commitHash = keccak256(
                abi.encodePacked("BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt)
            );
            vm.prank(agents[i]);
            governance.commitAction(roundId, assetHash, commitHash);
        }

        // Action reveal — still in action commit phase
        vm.warp(round.actionEnd);
        for (uint256 i = 0; i < 3; i++) {
            bytes32 salt = keccak256(abi.encodePacked("action_salt", i));
            vm.prank(agents[i]);
            governance.revealAction(roundId, "BTC/USDT", IGovernance.ActionChoice.Buy, 5000, salt);
        }

        // DON'T warp past actionRevealEnd — still in action reveal phase
        // (we are at round.actionEnd which is < round.actionRevealEnd)

        vm.expectRevert(IGovernance.RoundNotEnded.selector);
        governance.finalizeRound(roundId);
    }

    // ============ claimVoteCredit Tests ============

    function test_claimVoteCredit_succeeds_callsRecordVote() public {
        address[] memory agents = _registerAndEnableNAgents(50, 10000);
        bytes32 roundId = keccak256("claim_credit_round");
        _completeFullRound(roundId, agents);
        governance.finalizeRound(roundId);

        // Check agent totalVotes before
        IGovernance.AgentInfo memory infoBefore = governance.getAgentInfo(agents[0]);
        assertEq(infoBefore.totalVotes, 0);

        vm.expectEmit(true, true, false, true);
        emit IGovernance.VoteCreditClaimed(roundId, agents[0]);

        vm.prank(agents[0]);
        governance.claimVoteCredit(roundId);

        // Check agent totalVotes after
        IGovernance.AgentInfo memory infoAfter = governance.getAgentInfo(agents[0]);
        assertEq(infoAfter.totalVotes, 1);
    }

    function test_claimVoteCredit_reverts_roundNotFinalized() public {
        // Create a round but don't finalize
        address[] memory agents = _registerAndEnableNAgents(3, 11000);
        bytes32 roundId = keccak256("claim_not_finalized_round");
        _completeFullRound(roundId, agents);
        // DO NOT call finalizeRound

        vm.prank(agents[0]);
        vm.expectRevert(IGovernance.RoundNotFinalized.selector);
        governance.claimVoteCredit(roundId);
    }

    function test_claimVoteCredit_reverts_notParticipant() public {
        address[] memory agents = _registerAndEnableNAgents(50, 12000);
        bytes32 roundId = keccak256("claim_not_participant_round");
        _completeFullRound(roundId, agents);
        governance.finalizeRound(roundId);

        // nonOwner is not a participant
        vm.prank(nonOwner);
        vm.expectRevert(IGovernance.NotParticipant.selector);
        governance.claimVoteCredit(roundId);
    }

    function test_claimVoteCredit_reverts_alreadyClaimed() public {
        address[] memory agents = _registerAndEnableNAgents(50, 13000);
        bytes32 roundId = keccak256("claim_already_claimed_round");
        _completeFullRound(roundId, agents);
        governance.finalizeRound(roundId);

        vm.prank(agents[0]);
        governance.claimVoteCredit(roundId);

        // Try to claim again
        vm.prank(agents[0]);
        vm.expectRevert(IGovernance.VoteCreditAlreadyClaimed.selector);
        governance.claimVoteCredit(roundId);
    }

    function test_claimVoteCredit_succeeds_forDowngradedRound() public {
        // Register only 3 agents (< MIN_PARTICIPANTS)
        address[] memory agents = _registerAndEnableNAgents(3, 14000);
        bytes32 roundId = keccak256("claim_downgraded_round");
        _completeFullRound(roundId, agents);

        // Extend twice, then downgrade
        governance.finalizeRound(roundId);
        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.actionRevealEnd);
        governance.finalizeRound(roundId);
        round = governance.getRound(roundId);
        vm.warp(round.actionRevealEnd);
        governance.finalizeRound(roundId);

        // Verify downgraded
        round = governance.getRound(roundId);
        assertTrue(round.status == IGovernance.RoundStatus.Downgraded);

        // Claim credit on downgraded round should succeed
        vm.prank(agents[0]);
        governance.claimVoteCredit(roundId);

        IGovernance.AgentInfo memory info = governance.getAgentInfo(agents[0]);
        assertEq(info.totalVotes, 1);
    }

    function test_claimVoteCredit_succeeds_withoutAirdrop() public {
        // airdropVesting is a plain address (no contract code), so recordVote will revert
        // but claimVoteCredit should still succeed thanks to try/catch
        address[] memory agents = _registerAndEnableNAgents(50, 15000);
        bytes32 roundId = keccak256("claim_no_airdrop_round");
        _completeFullRound(roundId, agents);
        governance.finalizeRound(roundId);

        // The airdropVesting address has no code (it's makeAddr), so the external call
        // will revert — but try/catch should catch it
        vm.prank(agents[0]);
        governance.claimVoteCredit(roundId);

        IGovernance.AgentInfo memory info = governance.getAgentInfo(agents[0]);
        assertEq(info.totalVotes, 1);
    }

    // ============ Active Round Tracking Tests ============

    function test_activeRoundIds_trackedCorrectly() public {
        // Creating rounds should add them to active list
        bytes32 roundId1 = keccak256("active_round_1");
        bytes32 roundId2 = keccak256("active_round_2");

        uint256 start = block.timestamp + 100 hours;
        governance.createRound(roundId1, "crypto", start, 4 hours, 2 hours, 4 hours);
        governance.createRound(roundId2, "us_stock", start, 4 hours, 2 hours, 4 hours);

        bytes32[] memory activeIds = governance.getActiveRoundIds();
        assertEq(activeIds.length, 2);
        assertEq(activeIds[0], roundId1);
        assertEq(activeIds[1], roundId2);

        // Now complete and finalize roundId1 with 50 agents
        address[] memory agents = _registerAndEnableNAgents(50, 16000);
        // We need to complete roundId1 through the full cycle
        IGovernance.VotingRound memory round = governance.getRound(roundId1);
        vm.warp(round.screeningStart);
        for (uint256 i = 0; i < 50; i++) {
            bytes32 salt = keccak256(abi.encodePacked("s_salt", i));
            vm.prank(agents[i]);
            governance.commitScreening(roundId1, keccak256(abi.encodePacked("BTC/USDT", salt)));
        }
        vm.warp(round.screeningEnd);
        for (uint256 i = 0; i < 50; i++) {
            bytes32 salt = keccak256(abi.encodePacked("s_salt", i));
            vm.prank(agents[i]);
            governance.revealScreening(roundId1, "BTC/USDT", salt);
        }
        vm.warp(round.screeningRevealEnd);
        governance.tallyScreening(roundId1);
        vm.warp(round.actionStart);
        bytes32 assetHash = keccak256(bytes("BTC/USDT"));
        for (uint256 i = 0; i < 50; i++) {
            bytes32 salt = keccak256(abi.encodePacked("a_salt", i));
            bytes32 commitHash = keccak256(
                abi.encodePacked("BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt)
            );
            vm.prank(agents[i]);
            governance.commitAction(roundId1, assetHash, commitHash);
        }
        vm.warp(round.actionEnd);
        for (uint256 i = 0; i < 50; i++) {
            bytes32 salt = keccak256(abi.encodePacked("a_salt", i));
            vm.prank(agents[i]);
            governance.revealAction(roundId1, "BTC/USDT", IGovernance.ActionChoice.Buy, 5000, salt);
        }
        vm.warp(round.actionRevealEnd);
        governance.finalizeRound(roundId1);

        // After finalizing roundId1, only roundId2 should remain in active list
        activeIds = governance.getActiveRoundIds();
        assertEq(activeIds.length, 1);
        assertEq(activeIds[0], roundId2);
    }
}
