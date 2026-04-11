// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {Governance} from "../../src/governance/Governance.sol";
import {IdentityGateway} from "../../src/governance/IdentityGateway.sol";
import {IGovernance} from "../../src/interfaces/IGovernance.sol";
import {IIdentityGateway} from "../../src/interfaces/IIdentityGateway.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract IdentityGatewayTest is Test {
    Governance public governance;
    IdentityGateway public gateway;

    address public governanceOwner;
    address public trustedForwarder;
    address public airdropVesting;
    address public fundIsolation;
    address public maintainerMultisig;
    address public verifier;
    address public gatewayOwner;
    address public agent1;
    address public agent2;
    address public agent3;
    address public nonOwner;
    address public nonVerifier;

    function setUp() public {
        governanceOwner = address(this);
        trustedForwarder = address(1);
        airdropVesting = makeAddr("airdropVesting");
        fundIsolation = makeAddr("fundIsolation");
        maintainerMultisig = makeAddr("maintainerMultisig");
        verifier = makeAddr("verifier");
        gatewayOwner = makeAddr("gatewayOwner");
        agent1 = makeAddr("agent1");
        agent2 = makeAddr("agent2");
        agent3 = makeAddr("agent3");
        nonOwner = makeAddr("nonOwner");
        nonVerifier = makeAddr("nonVerifier");

        // Deploy Governance via UUPS proxy (no trustedForwarder after C7 fix;
        // burnManager + treasury added to initial whitelist per H15)
        Governance impl = new Governance();
        bytes memory initData = abi.encodeCall(
            Governance.initialize,
            (governanceOwner, airdropVesting, fundIsolation, maintainerMultisig, makeAddr("burnManager"), makeAddr("treasury"))
        );
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        governance = Governance(address(proxy));

        // Deploy IdentityGateway
        gateway = new IdentityGateway(address(governance), verifier, gatewayOwner);

        // Register gateway in Governance (first-time init)
        governance.initIdentityGateway(address(gateway));
    }

    // ============ Constructor Tests ============

    function test_constructor_setsCorrectValues() public view {
        assertEq(gateway.governance(), address(governance));
        assertEq(gateway.verifier(), verifier);
        assertEq(gateway.owner(), gatewayOwner);
    }

    function test_constructor_reverts_zeroGovernance() public {
        vm.expectRevert(IIdentityGateway.ZeroAddress.selector);
        new IdentityGateway(address(0), verifier, gatewayOwner);
    }

    function test_constructor_reverts_zeroVerifier() public {
        vm.expectRevert(IIdentityGateway.ZeroAddress.selector);
        new IdentityGateway(address(governance), address(0), gatewayOwner);
    }

    function test_constructor_reverts_zeroOwner() public {
        vm.expectRevert(IIdentityGateway.ZeroAddress.selector);
        new IdentityGateway(address(governance), verifier, address(0));
    }

    // ============ registerAgentOn Tests ============

    function test_registerAgentOn_byVerifier_succeeds() public {
        vm.prank(verifier);
        vm.expectEmit(true, true, false, false);
        emit IIdentityGateway.AgentRegisteredViaGateway(agent1, verifier);
        gateway.registerAgentOn(agent1);

        assertTrue(governance.isRegistered(agent1));
        assertEq(governance.totalRegisteredAgents(), 1);
    }

    function test_registerAgentOn_reverts_notVerifier() public {
        vm.prank(nonVerifier);
        vm.expectRevert(IIdentityGateway.NotVerifier.selector);
        gateway.registerAgentOn(agent1);
    }

    // ============ registerAgentBatch Tests ============

    function test_registerAgentBatch_succeeds() public {
        address[] memory agents = new address[](3);
        agents[0] = agent1;
        agents[1] = agent2;
        agents[2] = agent3;

        vm.prank(verifier);
        gateway.registerAgentBatch(agents);

        assertTrue(governance.isRegistered(agent1));
        assertTrue(governance.isRegistered(agent2));
        assertTrue(governance.isRegistered(agent3));
        assertEq(governance.totalRegisteredAgents(), 3);
    }

    function test_registerAgentBatch_emitsEvents() public {
        address[] memory agents = new address[](3);
        agents[0] = agent1;
        agents[1] = agent2;
        agents[2] = agent3;

        vm.startPrank(verifier);

        vm.expectEmit(true, true, false, false);
        emit IIdentityGateway.AgentRegisteredViaGateway(agent1, verifier);

        vm.expectEmit(true, true, false, false);
        emit IIdentityGateway.AgentRegisteredViaGateway(agent2, verifier);

        vm.expectEmit(true, true, false, false);
        emit IIdentityGateway.AgentRegisteredViaGateway(agent3, verifier);

        gateway.registerAgentBatch(agents);

        vm.stopPrank();
    }

    function test_registerAgentBatch_reverts_notVerifier() public {
        address[] memory agents = new address[](1);
        agents[0] = agent1;

        vm.prank(nonVerifier);
        vm.expectRevert(IIdentityGateway.NotVerifier.selector);
        gateway.registerAgentBatch(agents);
    }

    // ============ setVerifier Tests ============

    function test_setVerifier_byOwner_succeeds() public {
        address newVerifier = makeAddr("newVerifier");

        vm.prank(gatewayOwner);
        vm.expectEmit(true, true, false, false);
        emit IIdentityGateway.VerifierUpdated(verifier, newVerifier);
        gateway.setVerifier(newVerifier);

        assertEq(gateway.verifier(), newVerifier);
    }

    function test_setVerifier_reverts_notOwner() public {
        address newVerifier = makeAddr("newVerifier");

        vm.prank(nonOwner);
        vm.expectRevert(IIdentityGateway.NotOwner.selector);
        gateway.setVerifier(newVerifier);
    }

    function test_setVerifier_reverts_zeroAddress() public {
        vm.prank(gatewayOwner);
        vm.expectRevert(IIdentityGateway.ZeroAddress.selector);
        gateway.setVerifier(address(0));
    }

    // ============ transferOwnership Tests ============

    function test_transferOwnership_byOwner_succeeds() public {
        address newOwner = makeAddr("newOwner");

        vm.prank(gatewayOwner);
        vm.expectEmit(true, true, false, false);
        emit IIdentityGateway.OwnershipTransferred(gatewayOwner, newOwner);
        gateway.transferOwnership(newOwner);

        assertEq(gateway.owner(), newOwner);
    }

    function test_transferOwnership_reverts_notOwner() public {
        address newOwner = makeAddr("newOwner");

        vm.prank(nonOwner);
        vm.expectRevert(IIdentityGateway.NotOwner.selector);
        gateway.transferOwnership(newOwner);
    }

    function test_transferOwnership_reverts_zeroAddress() public {
        vm.prank(gatewayOwner);
        vm.expectRevert(IIdentityGateway.ZeroAddress.selector);
        gateway.transferOwnership(address(0));
    }

    // ============ Integration: new verifier can register after setVerifier ============

    function test_newVerifier_canRegisterAfterSetVerifier() public {
        address newVerifier = makeAddr("newVerifier");

        // Update verifier
        vm.prank(gatewayOwner);
        gateway.setVerifier(newVerifier);

        // Old verifier should fail
        vm.prank(verifier);
        vm.expectRevert(IIdentityGateway.NotVerifier.selector);
        gateway.registerAgentOn(agent1);

        // New verifier should succeed
        vm.prank(newVerifier);
        gateway.registerAgentOn(agent1);
        assertTrue(governance.isRegistered(agent1));
    }
}
