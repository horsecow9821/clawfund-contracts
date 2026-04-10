// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {IFundIsolation} from "../../src/interfaces/IFundIsolation.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

/// @title FundIsolationV2Test - Tests for governance role upgrade
/// @notice Validates setGovernance, dual-auth markCommunityVotePassed, and UUPS upgrade state preservation
contract FundIsolationV2Test is Test {
    OPCToken public token;
    FundIsolation public isolation;
    FundIsolation public impl;
    ERC1967Proxy public proxy;

    address public deployer;
    address public multisig;
    address public governanceAddr;
    address public managerA;
    address public managerB;
    address public alice;
    address public bob;
    address public randomUser;

    bytes32 public poolA;
    bytes32 public poolB;

    uint256 public constant TIMELOCK = 48 hours;
    uint256 public constant DEPOSIT_AMOUNT = 1_000_000 * 1e18;

    function setUp() public {
        deployer = address(this);
        multisig = makeAddr("multisig");
        governanceAddr = makeAddr("governance");
        managerA = makeAddr("managerA");
        managerB = makeAddr("managerB");
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        randomUser = makeAddr("randomUser");

        poolA = keccak256(abi.encodePacked("Treasury"));
        poolB = keccak256(abi.encodePacked("Airdrop"));

        // Deploy OPCToken
        token = new OPCToken();

        // Deploy FundIsolation via UUPS proxy
        impl = new FundIsolation();
        bytes memory initData = abi.encodeCall(FundIsolation.initialize, (address(token), multisig, TIMELOCK));
        proxy = new ERC1967Proxy(address(impl), initData);
        isolation = FundIsolation(address(proxy));

        // Register test pools
        isolation.registerPool(poolA, "Treasury", managerA);
        isolation.registerPool(poolB, "Airdrop", managerB);

        // Distribute tokens: alice gets all for testing
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = alice;
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);

        // Alice approves and deposits into poolA
        vm.prank(alice);
        token.approve(address(isolation), DEPOSIT_AMOUNT * 10);
        vm.prank(alice);
        isolation.deposit(poolA, DEPOSIT_AMOUNT);
    }

    // ============ setGovernance ============

    function test_setGovernance_byOwner_succeeds() public {
        vm.expectEmit(true, false, false, true);
        emit IFundIsolation.GovernanceSet(governanceAddr);
        isolation.setGovernance(governanceAddr);

        assertEq(isolation.governance(), governanceAddr);
    }

    function test_setGovernance_byNonOwner_reverts() public {
        vm.prank(alice);
        vm.expectRevert();
        isolation.setGovernance(governanceAddr);
    }

    function test_setGovernance_zeroAddress_reverts() public {
        vm.expectRevert(IFundIsolation.ZeroAddress.selector);
        isolation.setGovernance(address(0));
    }

    // ============ markCommunityVotePassed dual-auth ============

    function test_markCommunityVotePassed_byGovernance_succeeds() public {
        // Set governance first
        isolation.setGovernance(governanceAddr);

        // Create a proposal
        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, 50_000 * 1e18);

        // Governance marks vote passed
        vm.prank(governanceAddr);
        isolation.markCommunityVotePassed(proposalId);

        IFundIsolation.CrossPoolTransfer memory transfer = isolation.getTransfer(proposalId);
        assertTrue(transfer.communityVotePassed);
    }

    // Red-team S3-F2 (C4) fix: owner MUST NOT be able to mark community vote.
    // The old "backward compatibility" branch was the bug — it made the third
    // triple-lock fictional. Test is inverted to guard the fix.
    function test_markCommunityVotePassed_byOwner_reverts() public {
        // Create a proposal
        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, 50_000 * 1e18);

        // Even without setGovernance, owner must NOT be able to mark.
        vm.expectRevert(IFundIsolation.NotAuthorized.selector);
        isolation.markCommunityVotePassed(proposalId);
    }

    function test_markCommunityVotePassed_byRandomAddress_reverts() public {
        // Create a proposal
        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, 50_000 * 1e18);

        // Random address cannot mark vote passed
        vm.prank(randomUser);
        vm.expectRevert(IFundIsolation.NotAuthorized.selector);
        isolation.markCommunityVotePassed(proposalId);
    }

    // ============ UUPS upgrade state preservation ============

    function test_upgradePreservesExistingState() public {
        // --- Pre-upgrade state setup ---
        isolation.setGovernance(governanceAddr);

        vm.prank(alice);
        isolation.deposit(poolB, 200_000 * 1e18);

        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, 50_000 * 1e18);

        vm.prank(governanceAddr);
        isolation.markCommunityVotePassed(proposalId);

        // Snapshot scalar state before upgrade
        uint256 poolABalance = isolation.getPoolBalance(poolA);
        uint256 poolBBalance = isolation.getPoolBalance(poolB);
        uint256 preTransferCount = isolation.transferCount();

        // --- Perform UUPS upgrade (with C2/C5 72h timelock) ---
        FundIsolation newImpl = new FundIsolation();
        isolation.scheduleUpgrade(address(newImpl));
        vm.warp(block.timestamp + 72 hours + 1);
        isolation.upgradeToAndCall(address(newImpl), "");

        // --- Verify scalar state ---
        assertEq(isolation.token(), address(token), "token mismatch");
        assertEq(isolation.multisig(), multisig, "multisig mismatch");
        assertEq(isolation.governance(), governanceAddr, "governance mismatch");
        assertEq(isolation.timelock(), TIMELOCK, "timelock mismatch");
        assertEq(isolation.getPoolBalance(poolA), poolABalance, "poolA balance mismatch");
        assertEq(isolation.getPoolBalance(poolB), poolBBalance, "poolB balance mismatch");
        assertEq(isolation.transferCount(), preTransferCount, "transfer count mismatch");

        // Verify pool structs
        _verifyPoolsAfterUpgrade();

        // Verify transfer struct and execute post-upgrade
        _verifyTransferAndExecute(proposalId, poolABalance, poolBBalance);
    }

    function _verifyPoolsAfterUpgrade() internal view {
        IFundIsolation.Pool memory postPoolA = isolation.getPool(poolA);
        IFundIsolation.Pool memory postPoolB = isolation.getPool(poolB);
        assertEq(postPoolA.manager, managerA, "poolA manager mismatch");
        assertTrue(postPoolA.exists, "poolA should exist");
        assertEq(postPoolB.manager, managerB, "poolB manager mismatch");
        assertTrue(postPoolB.exists, "poolB should exist");
    }

    function _verifyTransferAndExecute(
        uint256 proposalId,
        uint256 poolABalance,
        uint256 poolBBalance
    ) internal {
        IFundIsolation.CrossPoolTransfer memory postTransfer = isolation.getTransfer(proposalId);
        assertEq(postTransfer.amount, 50_000 * 1e18, "transfer amount mismatch");
        assertEq(postTransfer.fromPool, poolA, "transfer fromPool mismatch");
        assertEq(postTransfer.toPool, poolB, "transfer toPool mismatch");
        assertTrue(postTransfer.communityVotePassed, "communityVotePassed should be true");
        assertEq(uint8(postTransfer.status), uint8(IFundIsolation.TransferStatus.Pending), "transfer status mismatch");

        // Verify the transfer can still be executed post-upgrade.
        // (No additional warp needed — the upgrade's 72h timelock already
        // advanced us past the cross-pool transfer's 48h timelock.)
        vm.prank(multisig);
        isolation.executeCrossPoolTransfer(proposalId);

        assertEq(isolation.getPoolBalance(poolA), poolABalance - 50_000 * 1e18, "poolA post-execution mismatch");
        assertEq(isolation.getPoolBalance(poolB), poolBBalance + 50_000 * 1e18, "poolB post-execution mismatch");
    }

    // ============ Governance cannot propose cross-pool transfers ============

    function test_governanceCannotCallProposeCrossPoolTransfer() public {
        isolation.setGovernance(governanceAddr);

        vm.prank(governanceAddr);
        vm.expectRevert(IFundIsolation.NotMultisig.selector);
        isolation.proposeCrossPoolTransfer(poolA, poolB, 50_000 * 1e18);
    }

    // ============ Multisig backward compatibility ============

    function test_multisigCanStillProposeCrossPoolTransfer() public {
        // Set governance (should not affect multisig's ability to propose)
        isolation.setGovernance(governanceAddr);

        // Multisig proposes
        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, 50_000 * 1e18);

        IFundIsolation.CrossPoolTransfer memory transfer = isolation.getTransfer(proposalId);
        assertEq(transfer.amount, 50_000 * 1e18);
        assertEq(transfer.fromPool, poolA);
        assertEq(transfer.toPool, poolB);
        assertEq(uint8(transfer.status), uint8(IFundIsolation.TransferStatus.Pending));

        // Full flow still works with governance marking vote
        vm.prank(governanceAddr);
        isolation.markCommunityVotePassed(proposalId);

        vm.warp(block.timestamp + TIMELOCK + 1);
        vm.prank(multisig);
        isolation.executeCrossPoolTransfer(proposalId);

        IFundIsolation.CrossPoolTransfer memory executed = isolation.getTransfer(proposalId);
        assertEq(uint8(executed.status), uint8(IFundIsolation.TransferStatus.Executed));
    }
}
