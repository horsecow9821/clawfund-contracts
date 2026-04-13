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
    address public burnManager;
    address public treasury;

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
        // Red-team S4-F2 fix: Governance no longer accepts trustedForwarder.
        // Red-team H15 fix: burnManager + treasury added to initial whitelist.
        burnManager = makeAddr("burnManager");
        treasury = makeAddr("treasury");
        Governance impl = new Governance();
        bytes memory initData = abi.encodeCall(
            Governance.initialize,
            (owner, airdropVesting, fundIsolation, maintainerMultisig, burnManager, treasury)
        );
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        governance = Governance(address(proxy));

        // Set identity gateway for gateway-based registration tests (first-time init)
        governance.initIdentityGateway(identityGateway);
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
        governance.initialize(owner, airdropVesting, fundIsolation, maintainerMultisig, burnManager, treasury);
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

    // ============ R2 RC2: Admin Setter Timelock Tests ============

    function test_RC2_initIdentityGateway_revertsIfAlreadySet() public {
        // identityGateway was set in setUp via initIdentityGateway
        vm.expectRevert(IGovernance.AlreadyInitialized.selector);
        governance.initIdentityGateway(makeAddr("other"));
    }

    function test_RC2_scheduleAdminChange_setIdentityGateway() public {
        bytes4 sel = bytes4(0x0ef1adcd);
        address newGw = makeAddr("newGateway");

        governance.scheduleAdminChange(sel, newGw);
        vm.warp(block.timestamp + 48 hours);
        governance.executeAdminChange(sel, newGw);

        assertEq(governance.identityGateway(), newGw);
    }

    function test_RC2_scheduleAdminChange_setAirdropVesting() public {
        bytes4 sel = bytes4(0x1e392c6f);
        address newAV = makeAddr("newAV");

        governance.scheduleAdminChange(sel, newAV);
        vm.warp(block.timestamp + 48 hours);
        governance.executeAdminChange(sel, newAV);

        assertEq(governance.airdropVesting(), newAV);
    }

    function test_RC2_scheduleAdminChange_setFundIsolation() public {
        bytes4 sel = bytes4(0xa59dda13);
        address newFI = makeAddr("newFI");

        governance.scheduleAdminChange(sel, newFI);
        vm.warp(block.timestamp + 48 hours);
        governance.executeAdminChange(sel, newFI);

        assertEq(governance.fundIsolation(), newFI);
    }

    function test_RC2_scheduleAdminChange_setMaintainerMultisig() public {
        bytes4 sel = bytes4(0xf613e6be);
        address newMs = makeAddr("newMs");

        governance.scheduleAdminChange(sel, newMs);
        vm.warp(block.timestamp + 48 hours);
        governance.executeAdminChange(sel, newMs);

        assertEq(governance.maintainerMultisig(), newMs);
    }

    function test_RC2_executeAdminChange_revertsBeforeDelay() public {
        bytes4 sel = bytes4(0x0ef1adcd);
        address newGw = makeAddr("newGw");

        governance.scheduleAdminChange(sel, newGw);
        vm.warp(block.timestamp + 47 hours);
        vm.expectRevert(abi.encodeWithSelector(IGovernance.AdminChangeNotReady.selector, block.timestamp + 1 hours));
        governance.executeAdminChange(sel, newGw);
    }

    function test_RC2_executeAdminChange_revertsAfterExpiry() public {
        bytes4 sel = bytes4(0x0ef1adcd);
        address newGw = makeAddr("newGw");

        governance.scheduleAdminChange(sel, newGw);
        vm.warp(block.timestamp + 48 hours + 48 hours + 1);
        vm.expectRevert(IGovernance.AdminChangeExpired.selector);
        governance.executeAdminChange(sel, newGw);
    }

    function test_RC2_cancelAdminChange() public {
        bytes4 sel = bytes4(0x0ef1adcd);
        address newGw = makeAddr("newGw");

        governance.scheduleAdminChange(sel, newGw);
        governance.cancelAdminChange(sel, newGw);

        vm.warp(block.timestamp + 48 hours);
        vm.expectRevert(IGovernance.NoPendingAdminChange.selector);
        governance.executeAdminChange(sel, newGw);
    }

    function test_RC2_scheduleAdminChange_revertsZeroAddress() public {
        bytes4 sel = bytes4(0x0ef1adcd);
        vm.expectRevert(IGovernance.ZeroAddress.selector);
        governance.scheduleAdminChange(sel, address(0));
    }

    function test_RC2_scheduleAdminChange_revertsInvalidSelector() public {
        vm.expectRevert(IGovernance.InvalidSelector.selector);
        governance.scheduleAdminChange(bytes4(0xdeadbeef), makeAddr("x"));
    }

    function test_RC2_scheduleAdminChange_revertsNonOwner() public {
        bytes4 sel = bytes4(0x0ef1adcd);
        vm.prank(nonOwner);
        vm.expectRevert();
        governance.scheduleAdminChange(sel, makeAddr("x"));
    }

    function test_RC2_whitelistSync_airdropVesting() public {
        bytes4 sel = bytes4(0x1e392c6f);
        address newAV = makeAddr("newAV");

        governance.scheduleAdminChange(sel, newAV);
        vm.warp(block.timestamp + 48 hours);
        governance.executeAdminChange(sel, newAV);

        // newAV should be whitelisted
        assertTrue(governance.isProposalTargetWhitelisted(newAV));
        // old airdropVesting should be removed from whitelist
        assertFalse(governance.isProposalTargetWhitelisted(airdropVesting));
    }

    function test_RC2_whitelistSync_fundIsolation() public {
        bytes4 sel = bytes4(0xa59dda13);
        address newFI = makeAddr("newFI");

        governance.scheduleAdminChange(sel, newFI);
        vm.warp(block.timestamp + 48 hours);
        governance.executeAdminChange(sel, newFI);

        assertTrue(governance.isProposalTargetWhitelisted(newFI));
        assertFalse(governance.isProposalTargetWhitelisted(fundIsolation));
    }

    // ============ UUPS Tests ============

    function test_authorizeUpgrade_succeeds_viaProposalWith14DayTimelock() public {
        address[] memory agents = _setupProposalAgents(50, 90000);

        // Deploy a new implementation to upgrade to
        GovernanceV2Mock newImpl = new GovernanceV2Mock();

        // Create ContractUpgrade proposal targeting self with upgradeToAndCall
        bytes memory callData = abi.encodeWithSelector(
            bytes4(0x4f1ef286), // upgradeToAndCall selector
            address(newImpl),
            ""
        );
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ContractUpgrade,
            "Upgrade governance to V2",
            address(governance),
            callData
        );

        // Vote with supermajority (10% quorum of 50 = 5, need 2/3 supermajority)
        address[] memory voters = new address[](5);
        for (uint256 i = 0; i < 5; i++) {
            voters[i] = agents[i];
        }

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        // Warp to commit start (after discussion period)
        vm.warp(p.commitStart);

        // Commit — all 5 vote FOR
        for (uint256 i = 0; i < 5; i++) {
            bytes32 salt = keccak256(abi.encodePacked("upgrade_salt", i));
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(abi.encodePacked(voters[i], true, salt));
            vm.prank(voters[i]);
            governance.commitProposalVote(proposalId, commitHash);
        }

        // Warp to reveal
        p = governance.getProposal(proposalId);
        vm.warp(p.commitEnd);

        // Reveal — all 5 vote FOR
        for (uint256 i = 0; i < 5; i++) {
            bytes32 salt = keccak256(abi.encodePacked("upgrade_salt", i));
            vm.prank(voters[i]);
            governance.revealProposalVote(proposalId, true, salt);
        }

        // Finalize
        vm.warp(p.revealEnd);
        governance.finalizeProposal(proposalId);

        // Warp past timelock (executeAfter)
        p = governance.getProposal(proposalId);
        vm.warp(p.executeAfter);

        // Execute — this should trigger the upgrade
        governance.executeProposal(proposalId);

        // Verify upgrade succeeded by calling V2-only function
        assertEq(GovernanceV2Mock(address(governance)).version(), 2);
    }

    function test_authorizeUpgrade_reverts_directOwnerCall() public {
        Governance newImpl = new Governance();

        // Owner directly calls upgradeToAndCall — should revert UnauthorizedUpgrade
        vm.expectRevert(IGovernance.UnauthorizedUpgrade.selector);
        governance.upgradeToAndCall(address(newImpl), "");

        // Non-owner also cannot upgrade
        vm.prank(nonOwner);
        vm.expectRevert(IGovernance.UnauthorizedUpgrade.selector);
        governance.upgradeToAndCall(address(newImpl), "");
    }

    function test_authorizeUpgrade_reverts_upgradeTo_directCall() public {
        Governance newImpl = new Governance();

        // Direct upgradeTo (selector 0x3659cfe6) should also revert
        vm.expectRevert(IGovernance.UnauthorizedUpgrade.selector);
        governance.upgradeToAndCall(address(newImpl), "");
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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", salt));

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

        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", keccak256("salt")));

        vm.prank(agent1);
        vm.expectRevert(IGovernance.VotingNotEnabled.selector);
        governance.commitScreening(roundId, commitHash);
    }

    function test_commitScreening_reverts_notRegistered() public {
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", keccak256("salt")));

        vm.prank(agent1);
        vm.expectRevert(IGovernance.NotRegistered.selector);
        governance.commitScreening(roundId, commitHash);
    }

    function test_commitScreening_reverts_notInCommitPhase_tooEarly() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        // Don't warp — still before screeningStart
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", keccak256("salt")));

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

        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", keccak256("salt")));

        vm.prank(agent1);
        vm.expectRevert(IGovernance.RoundNotInCommitPhase.selector);
        governance.commitScreening(roundId, commitHash);
    }

    function test_commitScreening_reverts_alreadyCommitted() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", keccak256("salt")));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, asset, salt));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", salt));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, asset, salt));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, longAsset, salt));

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
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(abi.encodePacked(agentAddr, asset, salt));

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

        // Agent1 commits (H9 fix: commit hash includes voter address)
        string memory asset1 = "BTC/USDT";
        bytes32 salt1 = keccak256("salt1");
        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent1, asset1, salt1)));

        // Agent2 commits (H9 fix: commit hash includes voter address)
        string memory asset2 = "ETH/USDT";
        bytes32 salt2 = keccak256("salt2");
        vm.prank(agent2);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent2, asset2, salt2)));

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
        // H9 fix: commit hash includes voter address
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent1, asset, salt)));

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
        // H9 fix: commit hash includes voter address
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent1, asset, salt)));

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
        // H9 fix: commit hash includes voter address
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent1, asset, salt)));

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
        // H9 fix: commit hash includes voter address
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent1, asset, salt1)));
        vm.prank(agent2);
        // H9 fix: commit hash includes voter address
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent2, asset, salt2)));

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

        // H9 fix: commit hash includes voter address
        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent1, "BTC/USDT", salt1)));
        vm.prank(agent2);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent2, "BTC/USDT", salt2)));
        vm.prank(agent3);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent3, "BTC/USDT", salt3)));
        vm.prank(agent4);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent4, "ETH/USDT", salt4)));
        vm.prank(agent5);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent5, "ETH/USDT", salt5)));
        vm.prank(agent6);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent6, "SOL/USDT", salt6)));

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

        // H9 fix: commit hash includes voter address
        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent1, "BTC/USDT", s1)));
        vm.prank(agent2);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent2, "BTC/USDT", s2)));
        vm.prank(agent3);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent3, "BTC/USDT", s3)));
        vm.prank(agent4);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent4, "ETH/USDT", s4)));
        vm.prank(agent5);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent5, "ETH/USDT", s5)));
        vm.prank(agent6);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent6, "SOL/USDT", s6)));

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

        // H9 fix: commit hash includes voter address
        vm.prank(agent1);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent1, "BTC/USDT", s1)));
        vm.prank(agent2);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent2, "BTC/USDT", s2)));
        vm.prank(agent3);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent3, "ETH/USDT", s3)));
        vm.prank(agent4);
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent4, "ETH/USDT", s4)));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "DOGE/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt));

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
        // H9 fix: commit hash includes voter address
        governance.commitScreening(roundId, keccak256(abi.encodePacked(agent1, "BTC/USDT", salt)));

        // Warp to screening reveal phase (before screening reveal end)
        // Screening reveal hasn't ended yet, so tally cannot happen
        vm.warp(round.screeningEnd + 1);

        bytes32 assetHash = keccak256(bytes("BTC/USDT"));
        bytes32 actionSalt = keccak256("action_salt");
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), actionSalt));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, asset, choice, positionBps, salt));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, asset, choice, positionBps, salt));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, asset, choice, positionBps, salt));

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
        // H9 fix: commit hash includes voter address
        commitHashes[0] = keccak256(abi.encodePacked(agent1, "BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt1));
        commitHashes[1] = keccak256(abi.encodePacked(agent1, "ETH/USDT", IGovernance.ActionChoice.Sell, uint256(3000), salt2));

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
        // H9 fix: commit hash includes voter address
        commitHashes[0] = keccak256(abi.encodePacked(agent1, "BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt1));
        commitHashes[1] = keccak256(abi.encodePacked(agent1, "ETH/USDT", IGovernance.ActionChoice.Sell, uint256(3000), salt2));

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
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent7, "BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt));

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

        // Agent1: Buy 5000 bps (H9 fix: commit hash includes voter address)
        bytes32 salt1 = keccak256("a1_salt");
        bytes32 commit1 = keccak256(abi.encodePacked(agent1, asset, IGovernance.ActionChoice.Buy, uint256(5000), salt1));
        vm.prank(agent1);
        governance.commitAction(roundId, assetHash, commit1);

        // Agent2: Buy 3000 bps (H9 fix: commit hash includes voter address)
        bytes32 salt2 = keccak256("a2_salt");
        bytes32 commit2 = keccak256(abi.encodePacked(agent2, asset, IGovernance.ActionChoice.Buy, uint256(3000), salt2));
        vm.prank(agent2);
        governance.commitAction(roundId, assetHash, commit2);

        // Agent3: Sell 7000 bps (H9 fix: commit hash includes voter address)
        bytes32 salt3 = keccak256("a3_salt");
        bytes32 commit3 = keccak256(abi.encodePacked(agent3, asset, IGovernance.ActionChoice.Sell, uint256(7000), salt3));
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
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(abi.encodePacked(agents[i], "BTC/USDT", salt));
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
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(
                abi.encodePacked(agents[i], "BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt)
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
            // H9 fix: commit hash includes voter address
            governance.commitScreening(roundId, keccak256(abi.encodePacked(agents[i], "BTC/USDT", salt)));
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
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(
                abi.encodePacked(agents[i], "BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt)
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
            // H9 fix: commit hash includes voter address
            governance.commitScreening(roundId1, keccak256(abi.encodePacked(agents[i], "BTC/USDT", salt)));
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
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(
                abi.encodePacked(agents[i], "BTC/USDT", IGovernance.ActionChoice.Buy, uint256(5000), salt)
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

    // ============ Proposal Helpers ============

    /// @dev Register N agents and enable voting. Returns array of agent addresses.
    ///      Uses a unique address base to avoid conflicts with other tests.
    function _setupProposalAgents(uint256 n, uint256 addrBase) internal returns (address[] memory agents) {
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

    /// @dev Helper to commit+reveal proposal votes for multiple agents.
    ///      supportCount agents vote FOR, rest vote AGAINST.
    function _voteOnProposal(
        uint256 proposalId,
        address[] memory agents,
        uint256 supportCount
    ) internal {
        IGovernance.Proposal memory p = governance.getProposal(proposalId);

        // If in discussion phase, warp to commit start
        if (p.status == IGovernance.ProposalStatus.Discussion) {
            vm.warp(p.commitStart);
        }

        // Commit phase
        for (uint256 i = 0; i < agents.length; i++) {
            bool support = i < supportCount;
            bytes32 salt = keccak256(abi.encodePacked("proposal_salt", i));
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(abi.encodePacked(agents[i], support, salt));
            vm.prank(agents[i]);
            governance.commitProposalVote(proposalId, commitHash);
        }

        // Warp to reveal phase
        vm.warp(p.commitEnd);

        // Reveal phase
        for (uint256 i = 0; i < agents.length; i++) {
            bool support = i < supportCount;
            bytes32 salt = keccak256(abi.encodePacked("proposal_salt", i));
            vm.prank(agents[i]);
            governance.revealProposalVote(proposalId, support, salt);
        }
    }

    // ============ createProposal Tests ============

    function test_createProposal_parameterChange_succeeds() public {
        address[] memory agents = _setupProposalAgents(50, 20000);

        // Create a ParameterChange proposal targeting Governance itself (addProposalTarget)
        address newTarget = makeAddr("newTarget");
        bytes memory callData = abi.encodeCall(IGovernance.addProposalTarget, (newTarget));

        vm.expectEmit(true, true, true, true);
        emit IGovernance.ProposalCreated(0, IGovernance.ProposalType.ParameterChange, agents[0]);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Add new target",
            address(governance),
            callData
        );

        assertEq(proposalId, 0);
        assertEq(governance.proposalCount(), 1);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        assertEq(p.id, 0);
        assertTrue(p.proposalType == IGovernance.ProposalType.ParameterChange);
        assertEq(p.proposer, agents[0]);
        assertEq(p.target, address(governance));
        assertTrue(p.status == IGovernance.ProposalStatus.Active);
        assertEq(p.commitStart, p.createdAt); // immediate for non-upgrade
        assertEq(p.commitEnd, p.commitStart + Constants.PROPOSAL_COMMIT_DURATION);
        assertEq(p.revealEnd, p.commitEnd + Constants.PROPOSAL_REVEAL_DURATION);
        assertEq(p.executeAfter, p.revealEnd + Constants.PARAM_CHANGE_TIMELOCK);
        assertEq(p.quorumSnapshot, 50);
    }

    function test_createProposal_contractUpgrade_startsInDiscussion() public {
        address[] memory agents = _setupProposalAgents(50, 20100);

        bytes memory callData = abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("newImpl"));

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ContractUpgrade,
            "Upgrade governance",
            address(governance),
            callData
        );

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Discussion);
        assertEq(p.commitStart, p.createdAt + Constants.DISCUSSION_PERIOD);
        assertEq(p.executeAfter, p.revealEnd + Constants.CONTRACT_UPGRADE_TIMELOCK);
    }

    function test_createProposal_reverts_invalidTarget() public {
        address[] memory agents = _setupProposalAgents(5, 20200);
        address randomAddr = makeAddr("notWhitelisted");

        vm.prank(agents[0]);
        vm.expectRevert(abi.encodeWithSelector(IGovernance.InvalidTarget.selector, randomAddr));
        governance.createProposal(
            IGovernance.ProposalType.General,
            "Invalid target",
            randomAddr,
            ""
        );
    }

    function test_createProposal_selfUpgrade_mustBeContractUpgradeType() public {
        address[] memory agents = _setupProposalAgents(5, 20300);

        // upgradeTo selector with ParameterChange type → should revert
        bytes memory callData = abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("newImpl"));

        vm.prank(agents[0]);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGovernance.InvalidProposalTypeForTarget.selector,
                IGovernance.ProposalType.ContractUpgrade,
                IGovernance.ProposalType.ParameterChange
            )
        );
        governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Try upgrade with wrong type",
            address(governance),
            callData
        );
    }

    function test_createProposal_selfNonUpgrade_allowsParameterChange() public {
        address[] memory agents = _setupProposalAgents(5, 20400);

        // addProposalTarget selector with ParameterChange → should succeed
        bytes memory callData = abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("someTarget")));

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Add target via param change",
            address(governance),
            callData
        );

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        assertTrue(p.proposalType == IGovernance.ProposalType.ParameterChange);
    }

    function test_createProposal_reverts_notRegistered() public {
        vm.prank(makeAddr("unregistered"));
        vm.expectRevert(IGovernance.NotRegistered.selector);
        governance.createProposal(
            IGovernance.ProposalType.General,
            "test",
            address(governance),
            ""
        );
    }

    // ============ commitProposalVote Tests ============

    function test_commitProposalVote_succeeds() public {
        address[] memory agents = _setupProposalAgents(50, 21000);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Test proposal",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t1")))
        );

        bool support = true;
        bytes32 salt = keccak256("vote_salt");
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agents[1], support, salt));

        vm.expectEmit(true, true, false, true);
        emit IGovernance.ProposalVoteCommitted(proposalId, agents[1], commitHash);

        vm.prank(agents[1]);
        governance.commitProposalVote(proposalId, commitHash);
    }

    function test_commitProposalVote_lazyTransitionsDiscussionToActive() public {
        address[] memory agents = _setupProposalAgents(50, 21100);

        // Create ContractUpgrade proposal (starts in Discussion)
        bytes memory callData = abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("newImpl"));
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ContractUpgrade,
            "Upgrade",
            address(governance),
            callData
        );

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Discussion);

        // Warp to commitStart
        vm.warp(p.commitStart);

        // First commit should transition Discussion → Active
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agents[1], true, keccak256("salt")));
        vm.prank(agents[1]);
        governance.commitProposalVote(proposalId, commitHash);

        p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Active);
    }

    function test_commitProposalVote_reverts_inDiscussion() public {
        address[] memory agents = _setupProposalAgents(50, 21200);

        bytes memory callData = abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("newImpl"));
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ContractUpgrade,
            "Upgrade",
            address(governance),
            callData
        );

        // Don't warp — still in discussion period
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agents[1], true, keccak256("salt")));
        vm.prank(agents[1]);
        vm.expectRevert(IGovernance.ProposalInDiscussion.selector);
        governance.commitProposalVote(proposalId, commitHash);
    }

    function test_commitProposalVote_reverts_alreadyCommitted() public {
        address[] memory agents = _setupProposalAgents(50, 21300);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.General,
            "Test",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t2")))
        );

        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agents[1], true, keccak256("salt")));
        vm.prank(agents[1]);
        governance.commitProposalVote(proposalId, commitHash);

        // Try again
        vm.prank(agents[1]);
        vm.expectRevert(IGovernance.AlreadyCommitted.selector);
        governance.commitProposalVote(proposalId, commitHash);
    }

    // ============ revealProposalVote Tests ============

    function test_revealProposalVote_succeeds() public {
        address[] memory agents = _setupProposalAgents(50, 21400);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Test",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t3")))
        );

        bool support = true;
        bytes32 salt = keccak256("reveal_salt");
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agents[1], support, salt));

        vm.prank(agents[1]);
        governance.commitProposalVote(proposalId, commitHash);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.commitEnd);

        vm.expectEmit(true, true, false, true);
        emit IGovernance.ProposalVoteRevealed(proposalId, agents[1], true);

        vm.prank(agents[1]);
        governance.revealProposalVote(proposalId, support, salt);

        // Check forVotes incremented
        p = governance.getProposal(proposalId);
        assertEq(p.forVotes, 1);
        assertEq(p.againstVotes, 0);
    }

    function test_revealProposalVote_reverts_hashMismatch() public {
        address[] memory agents = _setupProposalAgents(50, 21500);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.General,
            "Test",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t4")))
        );

        bytes32 salt = keccak256("salt");
        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agents[1], true, salt));

        vm.prank(agents[1]);
        governance.commitProposalVote(proposalId, commitHash);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.commitEnd);

        // Reveal with wrong support value
        vm.prank(agents[1]);
        vm.expectRevert(IGovernance.CommitHashMismatch.selector);
        governance.revealProposalVote(proposalId, false, salt);
    }

    // ============ finalizeProposal Tests ============

    function test_finalizeProposal_passes_simpleMajority() public {
        address[] memory agents = _setupProposalAgents(50, 22000);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Simple majority test",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t5")))
        );

        // 20% quorum of 50 = 10 voters needed
        // Vote 7 for, 4 against (11 total >= 10 quorum, 7 > 4 = simple majority)
        address[] memory voters = new address[](11);
        for (uint256 i = 0; i < 11; i++) {
            voters[i] = agents[i];
        }
        _voteOnProposal(proposalId, voters, 7);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.revealEnd);

        vm.expectEmit(true, false, false, true);
        emit IGovernance.ProposalFinalized(proposalId, IGovernance.ProposalStatus.Passed);

        governance.finalizeProposal(proposalId);

        p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Passed);
    }

    function test_finalizeProposal_passes_supermajority() public {
        address[] memory agents = _setupProposalAgents(50, 22100);

        bytes memory callData = abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("newImpl"));
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ContractUpgrade,
            "Upgrade test",
            address(governance),
            callData
        );

        // 10% quorum of 50 = 5 voters needed
        // Need 2/3 supermajority: at least ceil(5 * 6667 / 10000) = 4 for votes out of 5
        // Let's use 5 voters: 4 for, 1 against → 4/5 = 80% >= 66.67%
        // We use first 5 agents only
        address[] memory voters = new address[](5);
        for (uint256 i = 0; i < 5; i++) {
            voters[i] = agents[i];
        }

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        // Warp to commit start (after discussion period)
        vm.warp(p.commitStart);

        // Commit
        for (uint256 i = 0; i < 5; i++) {
            bool support = i < 4; // 4 for, 1 against
            bytes32 salt = keccak256(abi.encodePacked("proposal_salt", i));
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(abi.encodePacked(voters[i], support, salt));
            vm.prank(voters[i]);
            governance.commitProposalVote(proposalId, commitHash);
        }

        // Warp to reveal
        p = governance.getProposal(proposalId);
        vm.warp(p.commitEnd);

        // Reveal
        for (uint256 i = 0; i < 5; i++) {
            bool support = i < 4;
            bytes32 salt = keccak256(abi.encodePacked("proposal_salt", i));
            vm.prank(voters[i]);
            governance.revealProposalVote(proposalId, support, salt);
        }

        vm.warp(p.revealEnd);

        vm.expectEmit(true, false, false, true);
        emit IGovernance.ProposalFinalized(proposalId, IGovernance.ProposalStatus.Passed);

        governance.finalizeProposal(proposalId);

        p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Passed);
    }

    function test_finalizeProposal_rejected_insufficientSupport() public {
        address[] memory agents = _setupProposalAgents(50, 22200);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Will be rejected",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t6")))
        );

        // 20% quorum = 10. Vote 5 for, 6 against (11 total, quorum met, but 5 <= 6)
        address[] memory voters = new address[](11);
        for (uint256 i = 0; i < 11; i++) {
            voters[i] = agents[i];
        }
        _voteOnProposal(proposalId, voters, 5);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.revealEnd);

        vm.expectEmit(true, false, false, true);
        emit IGovernance.ProposalFinalized(proposalId, IGovernance.ProposalStatus.Rejected);

        governance.finalizeProposal(proposalId);

        p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Rejected);
    }

    function test_finalizeProposal_reverts_quorumNotReached() public {
        address[] memory agents = _setupProposalAgents(50, 22300);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Not enough votes",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t7")))
        );

        // Only 9 voters (quorum needs 10 for 20% of 50)
        address[] memory voters = new address[](9);
        for (uint256 i = 0; i < 9; i++) {
            voters[i] = agents[i];
        }
        _voteOnProposal(proposalId, voters, 9);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.revealEnd);

        vm.expectRevert(abi.encodeWithSelector(IGovernance.QuorumNotReached.selector, 10, 9));
        governance.finalizeProposal(proposalId);
    }

    function test_finalizeProposal_reverts_supermajorityNotReached() public {
        // ContractUpgrade: quorum 10% = 5 voters needed, supermajority 66.67%
        // Vote 4 for, 4 against (8 total > 5 quorum, but 4/8 = 50% < 66.67%) → Rejected
        address[] memory agents = _setupProposalAgents(50, 22400);

        bytes memory callData = abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("newImpl"));
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ContractUpgrade,
            "Supermajority fail test",
            address(governance),
            callData
        );

        address[] memory voters = new address[](8);
        for (uint256 i = 0; i < 8; i++) {
            voters[i] = agents[i];
        }

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.commitStart);

        // Commit: 4 for, 4 against
        for (uint256 i = 0; i < 8; i++) {
            bool support = i < 4;
            bytes32 salt = keccak256(abi.encodePacked("proposal_salt", i));
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(abi.encodePacked(voters[i], support, salt));
            vm.prank(voters[i]);
            governance.commitProposalVote(proposalId, commitHash);
        }

        p = governance.getProposal(proposalId);
        vm.warp(p.commitEnd);

        // Reveal
        for (uint256 i = 0; i < 8; i++) {
            bool support = i < 4;
            bytes32 salt = keccak256(abi.encodePacked("proposal_salt", i));
            vm.prank(voters[i]);
            governance.revealProposalVote(proposalId, support, salt);
        }

        vm.warp(p.revealEnd);

        // Should be rejected (quorum met, but supermajority not reached)
        vm.expectEmit(true, false, false, true);
        emit IGovernance.ProposalFinalized(proposalId, IGovernance.ProposalStatus.Rejected);

        governance.finalizeProposal(proposalId);

        p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Rejected);
    }

    function test_finalizeProposal_usesQuorumSnapshot() public {
        // Register 50 agents, create proposal (snapshot = 50), then register 50 more.
        // Quorum should be based on snapshot (50), not current (100).
        // 20% of 50 = 10 voters needed for quorum.
        address[] memory agents = _setupProposalAgents(50, 22500);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Quorum snapshot test",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t8")))
        );

        // Register 50 more agents AFTER proposal creation
        for (uint256 i = 0; i < 50; i++) {
            address newAgent = address(uint160(30000 + i));
            governance.registerAgent(newAgent);
        }

        // Quorum snapshot should still be 50 (not 100)
        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        assertEq(p.quorumSnapshot, 50);

        // 10 voters (20% of 50) voting FOR should pass
        address[] memory voters = new address[](10);
        for (uint256 i = 0; i < 10; i++) {
            voters[i] = agents[i];
        }
        _voteOnProposal(proposalId, voters, 10);

        p = governance.getProposal(proposalId);
        vm.warp(p.revealEnd);

        governance.finalizeProposal(proposalId);

        p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Passed);
    }

    // ============ executeProposal Tests ============

    function test_executeProposal_afterTimelock_succeeds() public {
        address[] memory agents = _setupProposalAgents(50, 23000);

        address newTarget = makeAddr("executeTarget");
        bytes memory callData = abi.encodeCall(IGovernance.addProposalTarget, (newTarget));

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Add target for execution",
            address(governance),
            callData
        );

        // Vote with enough support (10 for = 20% quorum, all for = simple majority)
        address[] memory voters = new address[](10);
        for (uint256 i = 0; i < 10; i++) {
            voters[i] = agents[i];
        }
        _voteOnProposal(proposalId, voters, 10);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.revealEnd);
        governance.finalizeProposal(proposalId);

        // Warp past timelock
        p = governance.getProposal(proposalId);
        vm.warp(p.executeAfter);

        // Verify target not whitelisted before execution
        assertFalse(governance.isProposalTarget(newTarget));

        vm.expectEmit(true, false, false, true);
        emit IGovernance.ProposalExecuted(proposalId);

        governance.executeProposal(proposalId);

        // Verify target IS whitelisted after execution
        assertTrue(governance.isProposalTarget(newTarget));

        p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Executed);
    }

    function test_executeProposal_reverts_timelockNotElapsed() public {
        address[] memory agents = _setupProposalAgents(50, 23100);

        bytes memory callData = abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t9")));

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Timelock test",
            address(governance),
            callData
        );

        address[] memory voters = new address[](10);
        for (uint256 i = 0; i < 10; i++) {
            voters[i] = agents[i];
        }
        _voteOnProposal(proposalId, voters, 10);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.revealEnd);
        governance.finalizeProposal(proposalId);

        // Don't warp past executeAfter — still within timelock
        p = governance.getProposal(proposalId);
        vm.warp(p.executeAfter - 1);

        vm.expectRevert(IGovernance.ProposalTimelockNotElapsed.selector);
        governance.executeProposal(proposalId);
    }

    function test_executeProposal_reverts_alreadyExecuted() public {
        address[] memory agents = _setupProposalAgents(50, 23200);

        bytes memory callData = abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t10")));

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Double execute test",
            address(governance),
            callData
        );

        address[] memory voters = new address[](10);
        for (uint256 i = 0; i < 10; i++) {
            voters[i] = agents[i];
        }
        _voteOnProposal(proposalId, voters, 10);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.revealEnd);
        governance.finalizeProposal(proposalId);

        p = governance.getProposal(proposalId);
        vm.warp(p.executeAfter);
        governance.executeProposal(proposalId);

        // Try to execute again
        vm.expectRevert(IGovernance.ProposalNotPassed.selector);
        governance.executeProposal(proposalId);
    }

    // ============ cancelProposal Tests ============

    function test_cancelProposal_byProposer_beforeCommitStart() public {
        address[] memory agents = _setupProposalAgents(50, 23300);

        // Create ContractUpgrade proposal (has discussion period, so commitStart > createdAt)
        bytes memory callData = abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("newImpl"));
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ContractUpgrade,
            "Cancel test",
            address(governance),
            callData
        );

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Discussion);

        vm.expectEmit(true, true, false, true);
        emit IGovernance.ProposalCancelled(proposalId, agents[0]);

        vm.prank(agents[0]);
        governance.cancelProposal(proposalId);

        p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Cancelled);
    }

    /// @notice S4-F7 updated: cancellation is now allowed during commit phase (until commitEnd).
    ///         This test verifies cancellation reverts AFTER commitEnd.
    function test_cancelProposal_reverts_afterCommitEnd() public {
        address[] memory agents = _setupProposalAgents(50, 23400);

        // Create ContractUpgrade proposal
        bytes memory callData = abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("newImpl"));
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ContractUpgrade,
            "Cancel after commit end",
            address(governance),
            callData
        );

        IGovernance.Proposal memory p = governance.getProposal(proposalId);

        // Warp to commitStart and commit a vote to transition status to Active
        vm.warp(p.commitStart);
        bytes32 commitHash = keccak256(abi.encodePacked(agents[1], true, keccak256("salt")));
        vm.prank(agents[1]);
        governance.commitProposalVote(proposalId, commitHash);

        // Warp to commitEnd (reveal phase starts)
        vm.warp(p.commitEnd);

        // Now try to cancel — should fail since status is Active and block.timestamp >= commitEnd
        vm.prank(agents[0]);
        vm.expectRevert(IGovernance.ProposalNotCancellable.selector);
        governance.cancelProposal(proposalId);
    }

    function test_cancelProposal_reverts_notProposer() public {
        address[] memory agents = _setupProposalAgents(50, 23500);

        bytes memory callData = abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("newImpl"));
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ContractUpgrade,
            "Not proposer cancel",
            address(governance),
            callData
        );

        // Agent 1 tries to cancel (not proposer)
        vm.prank(agents[1]);
        vm.expectRevert(IGovernance.NotProposer.selector);
        governance.cancelProposal(proposalId);
    }

    // ============ Target Whitelist Tests ============

    function test_addProposalTarget_viaProposal() public {
        address[] memory agents = _setupProposalAgents(50, 24000);

        address newTarget = makeAddr("newWhitelistTarget");
        bytes memory callData = abi.encodeCall(IGovernance.addProposalTarget, (newTarget));

        // Create proposal
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Add target",
            address(governance),
            callData
        );

        // Vote
        address[] memory voters = new address[](10);
        for (uint256 i = 0; i < 10; i++) {
            voters[i] = agents[i];
        }
        _voteOnProposal(proposalId, voters, 10);

        // Finalize
        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.revealEnd);
        governance.finalizeProposal(proposalId);

        // Execute
        p = governance.getProposal(proposalId);
        vm.warp(p.executeAfter);
        governance.executeProposal(proposalId);

        // Verify
        assertTrue(governance.isProposalTarget(newTarget));
    }

    function test_removeProposalTarget_viaProposal() public {
        address[] memory agents = _setupProposalAgents(50, 24100);

        // First add a new target
        address targetToRemove = makeAddr("targetToRemove");
        bytes memory addCallData = abi.encodeCall(IGovernance.addProposalTarget, (targetToRemove));

        vm.prank(agents[0]);
        uint256 addProposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Add then remove",
            address(governance),
            addCallData
        );

        address[] memory voters = new address[](10);
        for (uint256 i = 0; i < 10; i++) {
            voters[i] = agents[i];
        }
        _voteOnProposal(addProposalId, voters, 10);

        IGovernance.Proposal memory p = governance.getProposal(addProposalId);
        vm.warp(p.revealEnd);
        governance.finalizeProposal(addProposalId);

        p = governance.getProposal(addProposalId);
        vm.warp(p.executeAfter);
        governance.executeProposal(addProposalId);

        assertTrue(governance.isProposalTarget(targetToRemove));

        // Now create a proposal to remove it
        // M11: warp past proposal cooldown before creating second proposal
        vm.warp(block.timestamp + 7 days + 1);

        bytes memory removeCallData = abi.encodeCall(IGovernance.removeProposalTarget, (targetToRemove));

        vm.prank(agents[0]);
        uint256 removeProposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Remove target",
            address(governance),
            removeCallData
        );

        _voteOnProposal(removeProposalId, voters, 10);

        p = governance.getProposal(removeProposalId);
        vm.warp(p.revealEnd);
        governance.finalizeProposal(removeProposalId);

        p = governance.getProposal(removeProposalId);
        vm.warp(p.executeAfter);
        governance.executeProposal(removeProposalId);

        assertFalse(governance.isProposalTarget(targetToRemove));
    }

    function test_addProposalTarget_reverts_directCall() public {
        // Calling addProposalTarget directly (not via proposal execution) should revert
        vm.expectRevert(IGovernance.OnlySelf.selector);
        governance.addProposalTarget(makeAddr("directCallTarget"));
    }

    // ============ Initialize Whitelist Tests ============

    function test_initialize_whitelistsDefaultTargets() public view {
        assertTrue(governance.isProposalTarget(address(governance)));
        assertTrue(governance.isProposalTarget(airdropVesting));
        assertTrue(governance.isProposalTarget(fundIsolation));
    }

    // ============ Emergency Pause Tests ============

    function test_emergencyPause_byMaintainerMultisig_succeeds() public {
        vm.expectEmit(true, false, false, true);
        emit IGovernance.EmergencyPaused(maintainerMultisig);

        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        assertTrue(governance.paused());
    }

    function test_emergencyPause_reverts_notMaintainerMultisig() public {
        vm.prank(nonOwner);
        vm.expectRevert(IGovernance.NotMaintainerMultisig.selector);
        governance.emergencyPause();
    }

    function test_pause_blocksCommitScreening() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        // Pause
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agent1, "BTC/USDT", keccak256("salt")));

        vm.prank(agent1);
        vm.expectRevert(); // EnforcedPause from PausableUpgradeable
        governance.commitScreening(roundId, commitHash);
    }

    function test_pause_blocksCommitProposalVote() public {
        address[] memory agents = _setupProposalAgents(5, 40000);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Test pause blocks commit",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t_pause")))
        );

        // Pause
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        // H9 fix: commit hash includes voter address
        bytes32 commitHash = keccak256(abi.encodePacked(agents[1], true, keccak256("salt")));

        vm.prank(agents[1]);
        vm.expectRevert(); // EnforcedPause
        governance.commitProposalVote(proposalId, commitHash);
    }

    function test_pause_blocksExecuteProposal() public {
        address[] memory agents = _setupProposalAgents(50, 41000);

        bytes memory callData = abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t_exec")));

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Execute pause test",
            address(governance),
            callData
        );

        // Vote
        address[] memory voters = new address[](10);
        for (uint256 i = 0; i < 10; i++) {
            voters[i] = agents[i];
        }
        _voteOnProposal(proposalId, voters, 10);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.revealEnd);
        governance.finalizeProposal(proposalId);

        p = governance.getProposal(proposalId);
        vm.warp(p.executeAfter);

        // Pause
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        vm.expectRevert(); // EnforcedPause
        governance.executeProposal(proposalId);
    }

    function test_pause_allowsViewFunctions() public {
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        // Create a proposal
        vm.prank(agent1);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.General,
            "View test",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t_view")))
        );

        // Pause
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        // View functions should still work
        governance.getRound(roundId);
        governance.getProposal(proposalId);
        governance.isRegistered(agent1);
        governance.isVotingEnabled(agent1);
        governance.getAgentInfo(agent1);
        governance.totalRegisteredAgents();
        governance.totalVotingAgents();
        governance.getActiveRoundIds();
        governance.getActiveProposalIds();
    }

    function test_pause_allowsClaimVoteCredit() public {
        address[] memory agents = _registerAndEnableNAgents(50, 42000);
        bytes32 roundId = keccak256("claim_during_pause_round");
        _completeFullRound(roundId, agents);
        governance.finalizeRound(roundId);

        // Pause
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        // claimVoteCredit should still work during pause
        vm.prank(agents[0]);
        governance.claimVoteCredit(roundId);

        IGovernance.AgentInfo memory info = governance.getAgentInfo(agents[0]);
        assertEq(info.totalVotes, 1);
    }

    function test_pause_allowsEnableDisableVoting() public {
        governance.registerAgent(agent1);
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN + 1);

        // Pause
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        // enableVoting should work during pause
        vm.prank(agent1);
        governance.enableVoting();
        assertTrue(governance.isVotingEnabled(agent1));

        // disableVoting should work during pause
        vm.prank(agent1);
        governance.disableVoting();
        assertFalse(governance.isVotingEnabled(agent1));
    }

    function test_pause_allowsFinalizeProposal() public {
        address[] memory agents = _setupProposalAgents(50, 43000);

        bytes memory callData = abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t_fin")));

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Finalize during pause",
            address(governance),
            callData
        );

        // Vote
        address[] memory voters = new address[](10);
        for (uint256 i = 0; i < 10; i++) {
            voters[i] = agents[i];
        }
        _voteOnProposal(proposalId, voters, 10);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.revealEnd);

        // Pause before finalizing
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        // finalizeProposal should work during pause (no whenNotPaused)
        governance.finalizeProposal(proposalId);

        p = governance.getProposal(proposalId);
        assertTrue(p.status == IGovernance.ProposalStatus.Passed);
    }

    function test_unpause_byOwner_succeeds() public {
        vm.prank(maintainerMultisig);
        governance.emergencyPause();
        assertTrue(governance.paused());

        vm.expectEmit(true, false, false, true);
        emit IGovernance.EmergencyUnpaused(owner);

        governance.unpause();

        assertFalse(governance.paused());
    }

    function test_unpause_compensatesActiveRoundTimelines() public {
        // Register agents and create a round
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory roundBefore = governance.getRound(roundId);

        // Record original deadlines
        uint256 origScreeningEnd = roundBefore.screeningEnd;
        uint256 origScreeningRevealEnd = roundBefore.screeningRevealEnd;
        uint256 origActionStart = roundBefore.actionStart;
        uint256 origActionEnd = roundBefore.actionEnd;
        uint256 origActionRevealEnd = roundBefore.actionRevealEnd;

        // Warp to screening start so the round is active
        vm.warp(roundBefore.screeningStart);

        // Emergency pause
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        // Warp 2 hours (pause duration)
        uint256 pauseDuration = 2 hours;
        vm.warp(block.timestamp + pauseDuration);

        // Unpause
        governance.unpause();

        // Verify all round deadlines extended by pauseDuration
        IGovernance.VotingRound memory roundAfter = governance.getRound(roundId);
        assertEq(roundAfter.screeningEnd, origScreeningEnd + pauseDuration);
        assertEq(roundAfter.screeningRevealEnd, origScreeningRevealEnd + pauseDuration);
        assertEq(roundAfter.actionStart, origActionStart + pauseDuration);
        assertEq(roundAfter.actionEnd, origActionEnd + pauseDuration);
        assertEq(roundAfter.actionRevealEnd, origActionRevealEnd + pauseDuration);
        assertEq(roundAfter.pausedDuration, pauseDuration);
    }

    function test_unpause_compensatesActiveProposalTimelines() public {
        address[] memory agents = _setupProposalAgents(5, 44000);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Pause compensation test",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("t_comp")))
        );

        IGovernance.Proposal memory pBefore = governance.getProposal(proposalId);
        uint256 origCommitEnd = pBefore.commitEnd;
        uint256 origRevealEnd = pBefore.revealEnd;
        uint256 origExecuteAfter = pBefore.executeAfter;

        // Emergency pause
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        // Warp 3 hours
        uint256 pauseDuration = 3 hours;
        vm.warp(block.timestamp + pauseDuration);

        // Unpause
        governance.unpause();

        // Verify proposal deadlines extended
        IGovernance.Proposal memory pAfter = governance.getProposal(proposalId);
        assertEq(pAfter.commitEnd, origCommitEnd + pauseDuration);
        assertEq(pAfter.revealEnd, origRevealEnd + pauseDuration);
        assertEq(pAfter.executeAfter, origExecuteAfter + pauseDuration);
    }

    function test_unpause_compensatesDiscussionProposalCommitStart() public {
        address[] memory agents = _setupProposalAgents(5, 45000);

        // Create ContractUpgrade proposal (starts in Discussion)
        bytes memory callData = abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("newImpl"));
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ContractUpgrade,
            "Discussion pause test",
            address(governance),
            callData
        );

        IGovernance.Proposal memory pBefore = governance.getProposal(proposalId);
        assertTrue(pBefore.status == IGovernance.ProposalStatus.Discussion);
        uint256 origCommitStart = pBefore.commitStart;

        // Emergency pause
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        // Warp 1 hour
        uint256 pauseDuration = 1 hours;
        vm.warp(block.timestamp + pauseDuration);

        // Unpause
        governance.unpause();

        // commitStart should also be extended for Discussion proposals
        IGovernance.Proposal memory pAfter = governance.getProposal(proposalId);
        assertEq(pAfter.commitStart, origCommitStart + pauseDuration);
    }

    function test_unpause_revertsForNonOwner() public {
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        vm.prank(nonOwner);
        vm.expectRevert(IGovernance.NotAuthorized.selector);
        governance.unpause();
    }

    function test_unpause_compensatesMultipleActiveRounds() public {
        // Create two active rounds
        bytes32 roundId1 = keccak256("pause_round_1");
        bytes32 roundId2 = keccak256("pause_round_2");

        uint256 start = block.timestamp + 100 hours;
        governance.createRound(roundId1, "crypto", start, 4 hours, 2 hours, 4 hours);
        governance.createRound(roundId2, "us_stock", start, 4 hours, 2 hours, 4 hours);

        IGovernance.VotingRound memory r1Before = governance.getRound(roundId1);
        IGovernance.VotingRound memory r2Before = governance.getRound(roundId2);

        // Pause
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        uint256 pauseDuration = 4 hours;
        vm.warp(block.timestamp + pauseDuration);

        // Unpause
        governance.unpause();

        // Both rounds should be compensated
        IGovernance.VotingRound memory r1After = governance.getRound(roundId1);
        IGovernance.VotingRound memory r2After = governance.getRound(roundId2);

        assertEq(r1After.screeningEnd, r1Before.screeningEnd + pauseDuration);
        assertEq(r1After.actionRevealEnd, r1Before.actionRevealEnd + pauseDuration);
        assertEq(r1After.pausedDuration, pauseDuration);

        assertEq(r2After.screeningEnd, r2Before.screeningEnd + pauseDuration);
        assertEq(r2After.actionRevealEnd, r2Before.actionRevealEnd + pauseDuration);
        assertEq(r2After.pausedDuration, pauseDuration);
    }

    // ================================================================
    // Red-team H9 / S4-F1 regression: commit hash must bind voter
    // ================================================================

    /// @notice PoC for the copycat-commit sybil: Bob cannot reveal with
    ///         Alice's commit hash under the new format even if he's seen
    ///         Alice's hash on-chain.
    function test_H9_copycatCommit_rejected() public {
        _registerAndEnableAgent(agent1);
        _registerAndEnableAgent(agent2);

        bytes32 roundId = _createStandardRound();
        IGovernance.VotingRound memory round = governance.getRound(roundId);
        vm.warp(round.screeningStart);

        bytes32 salt = keccak256("aliceSalt");

        // Alice (agent1) commits "BTC/USDT".
        bytes32 aliceCommit = keccak256(abi.encodePacked(agent1, "BTC/USDT", salt));
        vm.prank(agent1);
        governance.commitScreening(roundId, aliceCommit);

        // Bob (agent2) copies Alice's commit hash verbatim and stores it
        // as his own. The commit itself accepts any bytes32; the security
        // binding is enforced at REVEAL time.
        vm.prank(agent2);
        governance.commitScreening(roundId, aliceCommit);

        // Reveal window
        vm.warp(round.screeningEnd);

        // Alice reveals — valid.
        vm.prank(agent1);
        governance.revealScreening(roundId, "BTC/USDT", salt);

        // Bob tries to reveal with Alice's salt + asset. Under the new
        // format, his recomputed hash is keccak(bob, asset, salt), which
        // does NOT match the copied aliceCommit stored under his slot.
        vm.prank(agent2);
        vm.expectRevert(IGovernance.CommitHashMismatch.selector);
        governance.revealScreening(roundId, "BTC/USDT", salt);
    }

    // ================================================================
    // Red-team H10 / S4-F3 regression: upgrade selector check on ALL targets
    // ================================================================

    /// @notice A ParameterChange proposal carrying upgradeTo calldata for a
    ///         non-self target must be rejected at createProposal time.
    function test_H10_upgradeSelectorOnNonSelfTarget_rejected() public {
        _registerAndEnableAgent(agent1);

        // Governance's initializer whitelisted airdropVesting, so we can
        // target it; but we must NOT be able to use ParameterChange as a
        // sneak path for an upgrade call.
        bytes memory upgradeCalldata =
            abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("maliciousImpl"));

        vm.prank(agent1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGovernance.InvalidProposalTypeForTarget.selector,
                IGovernance.ProposalType.ContractUpgrade,
                IGovernance.ProposalType.ParameterChange
            )
        );
        governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "malicious upgrade via param change",
            airdropVesting,
            upgradeCalldata
        );
    }

    /// @notice Same check for upgradeToAndCall selector (0x4f1ef286)
    function test_H10_upgradeToAndCallSelectorOnNonSelfTarget_rejected() public {
        _registerAndEnableAgent(agent1);

        bytes memory calldata_ = abi.encodeWithSelector(
            bytes4(0x4f1ef286), makeAddr("maliciousImpl"), bytes("")
        );

        vm.prank(agent1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGovernance.InvalidProposalTypeForTarget.selector,
                IGovernance.ProposalType.ContractUpgrade,
                IGovernance.ProposalType.General
            )
        );
        governance.createProposal(
            IGovernance.ProposalType.General,
            "malicious upgradeToAndCall via general",
            fundIsolation,
            calldata_
        );
    }

    // ================================================================
    // Red-team H15 / S5-F7 regression: BurnManager + Treasury in whitelist
    // ================================================================

    /// @notice burnManager and treasury are pre-whitelisted at initialize.
    function test_H15_burnManagerInInitialWhitelist() public view {
        assertTrue(governance.isProposalTargetWhitelisted(burnManager));
        assertTrue(governance.isProposalTargetWhitelisted(treasury));
    }

    // ================================================================
    // Red-team H11 / S4-F4 regression: registerAgent gate when gateway == 0
    // ================================================================

    /// @notice Before setIdentityGateway, only owner can register agents.
    function test_H11_registerAgent_ownerOnlyBeforeGateway() public {
        // Deploy a fresh Governance without setting identityGateway.
        Governance impl = new Governance();
        bytes memory initData = abi.encodeCall(
            Governance.initialize,
            (owner, airdropVesting, fundIsolation, maintainerMultisig, burnManager, treasury)
        );
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        Governance freshGov = Governance(address(proxy));

        // Owner can register.
        freshGov.registerAgent(agent1);
        assertTrue(freshGov.isRegistered(agent1));

        // Non-owner (even agent2) cannot, because gateway is still 0.
        vm.prank(agent2);
        vm.expectRevert(IGovernance.NotOwnerOrGateway.selector);
        freshGov.registerAgent(agent3);
    }

    // ============ M10: unpause auto-lift after 72h Tests ============

    function test_M10_unpause_ownerCanUnpauseImmediately() public {
        vm.prank(maintainerMultisig);
        governance.emergencyPause();
        assertTrue(governance.paused());

        // Owner can unpause immediately (no 72h wait)
        governance.unpause();
        assertFalse(governance.paused());
    }

    function test_M10_unpause_anyoneAfter72h() public {
        vm.prank(maintainerMultisig);
        governance.emergencyPause();
        assertTrue(governance.paused());

        // Warp past 72 hours
        vm.warp(block.timestamp + 72 hours);

        // Anyone can unpause after 72h
        vm.prank(nonOwner);
        governance.unpause();
        assertFalse(governance.paused());
    }

    function test_M10_unpause_revertsNonOwnerBefore72h() public {
        vm.prank(maintainerMultisig);
        governance.emergencyPause();
        assertTrue(governance.paused());

        // Warp 71 hours (still before 72h)
        vm.warp(block.timestamp + 71 hours);

        // Non-owner cannot unpause before 72h
        vm.prank(nonOwner);
        vm.expectRevert(IGovernance.NotAuthorized.selector);
        governance.unpause();

        // Still paused
        assertTrue(governance.paused());
    }

    function test_M10_unpause_autoLiftPreservesTimelineCompensation() public {
        // Create an active round and a proposal to verify compensation
        _registerAndEnableAgent(agent1);
        bytes32 roundId = _createStandardRound();

        IGovernance.VotingRound memory roundBefore = governance.getRound(roundId);
        uint256 origScreeningEnd = roundBefore.screeningEnd;

        // Emergency pause
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        // Warp past 72 hours
        uint256 pauseDuration = 73 hours;
        vm.warp(block.timestamp + pauseDuration);

        // Anyone can unpause via auto-lift
        vm.prank(nonOwner);
        governance.unpause();

        // Verify timeline compensation was applied
        IGovernance.VotingRound memory roundAfter = governance.getRound(roundId);
        assertEq(roundAfter.screeningEnd, origScreeningEnd + pauseDuration);
    }

    // ============ M11: createProposal cooldown + max active Tests ============

    function test_M11_createProposal_cooldown() public {
        address[] memory agents = _setupProposalAgents(5, 60000);

        // First proposal succeeds
        vm.prank(agents[0]);
        governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Proposal 1",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("m11_t1")))
        );

        // Second proposal within 7 days reverts
        vm.prank(agents[0]);
        vm.expectRevert(IGovernance.ProposalCooldown.selector);
        governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Proposal 2",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("m11_t2")))
        );

        // After 7 days, second proposal succeeds
        vm.warp(block.timestamp + 7 days);
        vm.prank(agents[0]);
        governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Proposal 2 after cooldown",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("m11_t2b")))
        );
    }

    function test_M11_createProposal_maxActive() public {
        address[] memory agents = _setupProposalAgents(5, 61000);

        // Create 3 proposals (maximum allowed)
        for (uint256 i = 0; i < 3; i++) {
            vm.warp(block.timestamp + 7 days + 1);
            vm.prank(agents[0]);
            governance.createProposal(
                IGovernance.ProposalType.ParameterChange,
                "Proposal",
                address(governance),
                abi.encodeCall(IGovernance.addProposalTarget, (address(uint160(70000 + i))))
            );
        }

        // 4th proposal reverts (max active reached)
        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(agents[0]);
        vm.expectRevert(IGovernance.TooManyActiveProposals.selector);
        governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Proposal 4",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("m11_t4")))
        );
    }

    function test_M11_activeCountDecreasesOnFinalize() public {
        address[] memory agents = _setupProposalAgents(5, 62000);

        // Create a proposal
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Finalize test",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("m11_fin")))
        );

        // Vote on it and finalize
        _voteOnProposal(proposalId, agents, 5);

        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        vm.warp(p.revealEnd);
        governance.finalizeProposal(proposalId);

        // After finalize, agent can create more proposals (active count decreased)
        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(agents[0]);
        governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "After finalize",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("m11_fin2")))
        );
    }

    function test_M11_activeCountDecreasesOnCancel() public {
        address[] memory agents = _setupProposalAgents(5, 63000);

        // Create a proposal
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ContractUpgrade,
            "Cancel test",
            address(governance),
            abi.encodeWithSelector(bytes4(0x3659cfe6), makeAddr("newImpl"))
        );

        // Cancel it
        vm.prank(agents[0]);
        governance.cancelProposal(proposalId);

        // After cancel, agent can create more proposals (active count decreased)
        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(agents[0]);
        governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "After cancel",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("m11_can2")))
        );
    }

    /// @notice S4-F7: non-upgrade proposals can now be cancelled during commit phase.
    function test_S4F7_cancelParameterChangeProposalDuringCommit() public {
        address[] memory agents = _setupProposalAgents(5, 63000);

        // Create a ParameterChange proposal (no Discussion phase)
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Param change test",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("s4f7_target")))
        );

        // Before the fix, this would revert because commitStart == creation time.
        // Now it's cancellable until commitEnd.
        vm.prank(agents[0]);
        governance.cancelProposal(proposalId);
    }

    /// @notice S4-F7: proposals cannot be cancelled after reveal phase starts.
    function test_S4F7_cancelReverts_afterCommitEnd() public {
        address[] memory agents = _setupProposalAgents(5, 63000);

        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Param change test 2",
            address(governance),
            abi.encodeCall(IGovernance.addProposalTarget, (makeAddr("s4f7_target2")))
        );

        // Warp past commitEnd → should be uncancellable
        vm.warp(block.timestamp + 3 days + 1);

        vm.prank(agents[0]);
        vm.expectRevert(IGovernance.ProposalNotCancellable.selector);
        governance.cancelProposal(proposalId);
    }

    // ============ M12: setter whitelist sync Tests (updated for RC2 timelock) ============

    function test_M12_setAirdropVesting_syncsWhitelist() public {
        assertTrue(governance.isProposalTarget(airdropVesting));

        bytes4 sel = bytes4(0x1e392c6f);
        address newAV = makeAddr("newAirdropVesting_M12");
        governance.scheduleAdminChange(sel, newAV);
        vm.warp(block.timestamp + 48 hours);
        governance.executeAdminChange(sel, newAV);

        assertFalse(governance.isProposalTarget(airdropVesting));
        assertTrue(governance.isProposalTarget(newAV));
    }

    function test_M12_setFundIsolation_syncsWhitelist() public {
        assertTrue(governance.isProposalTarget(fundIsolation));

        bytes4 sel = bytes4(0xa59dda13);
        address newFI = makeAddr("newFundIsolation_M12");
        governance.scheduleAdminChange(sel, newFI);
        vm.warp(block.timestamp + 48 hours);
        governance.executeAdminChange(sel, newFI);

        assertFalse(governance.isProposalTarget(fundIsolation));
        assertTrue(governance.isProposalTarget(newFI));
    }

    function test_M12_setAirdropVesting_doubleRotation() public {
        bytes4 sel = bytes4(0x1e392c6f);
        address first = makeAddr("av_first");
        address second = makeAddr("av_second");

        governance.scheduleAdminChange(sel, first);
        vm.warp(block.timestamp + 48 hours);
        governance.executeAdminChange(sel, first);
        assertFalse(governance.isProposalTarget(airdropVesting));
        assertTrue(governance.isProposalTarget(first));

        governance.scheduleAdminChange(sel, second);
        vm.warp(block.timestamp + 48 hours);
        governance.executeAdminChange(sel, second);
        assertFalse(governance.isProposalTarget(first));
        assertTrue(governance.isProposalTarget(second));
    }

    // ============ RH2: deactivateAgent Tests ============

    /// @notice Owner can deactivate a registered agent; registeredCount decreases
    function test_RH2_deactivateAgent_byOwner() public {
        governance.registerAgent(agent1);
        assertEq(governance.totalRegisteredAgents(), 1);
        assertTrue(governance.isRegistered(agent1));

        vm.expectEmit(true, false, false, false);
        emit IGovernance.AgentDeactivated(agent1);
        governance.deactivateAgent(agent1);

        assertFalse(governance.isRegistered(agent1));
        assertEq(governance.totalRegisteredAgents(), 0);
    }

    /// @notice The agent itself can self-deactivate
    function test_RH2_deactivateAgent_bySelf() public {
        governance.registerAgent(agent1);
        assertEq(governance.totalRegisteredAgents(), 1);

        vm.prank(agent1);
        vm.expectEmit(true, false, false, false);
        emit IGovernance.AgentDeactivated(agent1);
        governance.deactivateAgent(agent1);

        assertFalse(governance.isRegistered(agent1));
        assertEq(governance.totalRegisteredAgents(), 0);
    }

    /// @notice Deactivating a non-registered (or already-deactivated) address reverts
    function test_RH2_deactivateAgent_revertsIfNotRegistered() public {
        // agent1 was never registered
        vm.expectRevert(IGovernance.NotRegistered.selector);
        governance.deactivateAgent(agent1);
    }

    /// @notice A third party (neither owner nor the agent) cannot deactivate
    function test_RH2_deactivateAgent_revertsIfNotAuthorized() public {
        governance.registerAgent(agent1);

        vm.prank(nonOwner);
        vm.expectRevert(IGovernance.NotAuthorized.selector);
        governance.deactivateAgent(agent1);
    }

    /// @notice If agent had voting enabled, deactivation also decrements votingCount
    function test_RH2_deactivateAgent_votingCountDecreases() public {
        governance.registerAgent(agent1);
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN + 1);
        vm.prank(agent1);
        governance.enableVoting();
        assertEq(governance.totalVotingAgents(), 1);

        governance.deactivateAgent(agent1);

        assertFalse(governance.isRegistered(agent1));
        assertEq(governance.totalRegisteredAgents(), 0);
        assertEq(governance.totalVotingAgents(), 0);
    }
}

/// @dev Minimal V2 mock for testing upgrade path
contract GovernanceV2Mock is Governance {
    constructor() Governance() {}

    function version() external pure returns (uint256) {
        return 2;
    }
}
