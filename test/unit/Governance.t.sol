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
}
