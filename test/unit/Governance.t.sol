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
}
