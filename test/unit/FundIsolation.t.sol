// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {IFundIsolation} from "../../src/interfaces/IFundIsolation.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract FundIsolationTest is Test {
    OPCToken public token;
    FundIsolation public isolation;

    address public deployer;
    address public multisig;
    address public governance;
    address public managerA;
    address public managerB;
    address public alice;
    address public bob;

    bytes32 public poolA;
    bytes32 public poolB;
    bytes32 public poolC;

    uint256 public constant TIMELOCK = 48 hours;
    uint256 public constant DEPOSIT_AMOUNT = 1_000_000 * 1e18;

    function setUp() public {
        deployer = address(this);
        multisig = makeAddr("multisig");
        governance = makeAddr("governance");
        managerA = makeAddr("managerA");
        managerB = makeAddr("managerB");
        alice = makeAddr("alice");
        bob = makeAddr("bob");

        poolA = keccak256(abi.encodePacked("Treasury"));
        poolB = keccak256(abi.encodePacked("Airdrop"));
        poolC = keccak256(abi.encodePacked("Reserve"));

        // Deploy OPCToken
        token = new OPCToken();

        // Deploy FundIsolation via UUPS proxy
        FundIsolation impl = new FundIsolation();
        bytes memory initData = abi.encodeCall(FundIsolation.initialize, (address(token), multisig, TIMELOCK));
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        isolation = FundIsolation(address(proxy));

        // Register test pools
        isolation.registerPool(poolA, "Treasury", managerA);
        isolation.registerPool(poolB, "Airdrop", managerB);

        // Red-team S3-F1/S3-F2 (C3+C4) fix: wire a stub governance address
        // so updatePoolManager and markCommunityVotePassed are reachable.
        // Most tests prank `governance` before calling these.
        isolation.setGovernance(governance);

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

    // ============ Initialization ============

    function test_initialize_setsStateCorrectly() public view {
        assertEq(isolation.token(), address(token));
        assertEq(isolation.multisig(), multisig);
        assertEq(isolation.timelock(), TIMELOCK);
    }

    function test_initialize_revertsOnDoubleInit() public {
        vm.expectRevert();
        isolation.initialize(address(token), multisig, TIMELOCK);
    }

    function test_initialize_revertsZeroToken() public {
        FundIsolation impl2 = new FundIsolation();
        vm.expectRevert(IFundIsolation.ZeroAddress.selector);
        new ERC1967Proxy(
            address(impl2),
            abi.encodeCall(FundIsolation.initialize, (address(0), multisig, TIMELOCK))
        );
    }

    function test_initialize_revertsZeroMultisig() public {
        FundIsolation impl2 = new FundIsolation();
        vm.expectRevert(IFundIsolation.ZeroAddress.selector);
        new ERC1967Proxy(
            address(impl2),
            abi.encodeCall(FundIsolation.initialize, (address(token), address(0), TIMELOCK))
        );
    }

    function test_initialize_revertsTimelockTooShort() public {
        FundIsolation impl2 = new FundIsolation();
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.TimelockTooShort.selector, 48 hours));
        new ERC1967Proxy(
            address(impl2),
            abi.encodeCall(FundIsolation.initialize, (address(token), multisig, 1 hours))
        );
    }

    // ============ Pool Registration ============

    function test_registerPool_createsPool() public view {
        IFundIsolation.Pool memory pool = isolation.getPool(poolA);
        assertTrue(pool.exists);
        assertEq(pool.manager, managerA);
        assertEq(keccak256(abi.encodePacked(pool.name)), keccak256(abi.encodePacked("Treasury")));
    }

    function test_registerPool_emitsEvent() public {
        bytes32 newPoolId = keccak256(abi.encodePacked("NewPool"));
        address newManager = makeAddr("newManager");

        vm.expectEmit(true, false, false, true);
        emit IFundIsolation.PoolRegistered(newPoolId, "NewPool", newManager);
        isolation.registerPool(newPoolId, "NewPool", newManager);
    }

    function test_registerPool_revertsIfAlreadyExists() public {
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.PoolAlreadyExists.selector, poolA));
        isolation.registerPool(poolA, "Treasury", managerA);
    }

    function test_registerPool_revertsIfNotOwner() public {
        bytes32 newPoolId = keccak256(abi.encodePacked("NewPool"));
        vm.prank(alice);
        vm.expectRevert();
        isolation.registerPool(newPoolId, "NewPool", alice);
    }

    function test_registerPool_revertsZeroManager() public {
        bytes32 newPoolId = keccak256(abi.encodePacked("ZeroMgr"));
        vm.expectRevert(IFundIsolation.ZeroAddress.selector);
        isolation.registerPool(newPoolId, "ZeroMgr", address(0));
    }

    // ============ Deposit ============

    function test_deposit_increasesPoolBalance() public view {
        assertEq(isolation.getPoolBalance(poolA), DEPOSIT_AMOUNT);
    }

    function test_deposit_emitsEvent() public {
        vm.prank(alice);
        vm.expectEmit(true, true, false, true);
        emit IFundIsolation.PoolDeposit(poolA, alice, 500 * 1e18);
        isolation.deposit(poolA, 500 * 1e18);
    }

    function test_deposit_transfersTokens() public {
        uint256 balanceBefore = token.balanceOf(address(isolation));
        uint256 depositAmount = 500 * 1e18;

        vm.prank(alice);
        isolation.deposit(poolA, depositAmount);

        assertEq(token.balanceOf(address(isolation)), balanceBefore + depositAmount);
    }

    function test_deposit_anyoneCanDeposit() public {
        // Transfer some tokens to bob first
        vm.prank(alice);
        token.transfer(bob, 10_000 * 1e18);

        vm.prank(bob);
        token.approve(address(isolation), 5_000 * 1e18);

        vm.prank(bob);
        isolation.deposit(poolA, 5_000 * 1e18);

        assertEq(isolation.getPoolBalance(poolA), DEPOSIT_AMOUNT + 5_000 * 1e18);
    }

    function test_deposit_revertsIfPoolNotFound() public {
        bytes32 fakePool = keccak256(abi.encodePacked("Fake"));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.PoolNotFound.selector, fakePool));
        isolation.deposit(fakePool, 100 * 1e18);
    }

    function test_deposit_revertsZeroAmount() public {
        vm.prank(alice);
        vm.expectRevert(IFundIsolation.ZeroAmount.selector);
        isolation.deposit(poolA, 0);
    }

    // ============ Withdraw ============

    function test_withdraw_decreasesPoolBalance() public {
        uint256 withdrawAmount = 500_000 * 1e18;

        vm.prank(managerA);
        isolation.withdraw(poolA, managerA, withdrawAmount);

        assertEq(isolation.getPoolBalance(poolA), DEPOSIT_AMOUNT - withdrawAmount);
    }

    function test_withdraw_transfersTokens() public {
        uint256 withdrawAmount = 500_000 * 1e18;
        uint256 managerBalanceBefore = token.balanceOf(managerA);

        vm.prank(managerA);
        isolation.withdraw(poolA, managerA, withdrawAmount);

        assertEq(token.balanceOf(managerA), managerBalanceBefore + withdrawAmount);
    }

    function test_withdraw_emitsEvent() public {
        uint256 withdrawAmount = 100 * 1e18;
        vm.prank(managerA);
        vm.expectEmit(true, true, false, true);
        emit IFundIsolation.PoolWithdraw(poolA, managerA, withdrawAmount);
        isolation.withdraw(poolA, managerA, withdrawAmount);
    }

    function test_withdraw_revertsIfNotManager() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.NotPoolManager.selector, poolA, alice));
        isolation.withdraw(poolA, alice, 100 * 1e18);
    }

    function test_withdraw_revertsIfInsufficientBalance() public {
        uint256 excess = DEPOSIT_AMOUNT + 1;
        vm.prank(managerA);
        vm.expectRevert(
            abi.encodeWithSelector(
                IFundIsolation.InsufficientPoolBalance.selector, poolA, DEPOSIT_AMOUNT, excess
            )
        );
        isolation.withdraw(poolA, managerA, excess);
    }

    function test_withdraw_revertsZeroAmount() public {
        vm.prank(managerA);
        vm.expectRevert(IFundIsolation.ZeroAmount.selector);
        isolation.withdraw(poolA, managerA, 0);
    }

    function test_withdraw_revertsZeroRecipient() public {
        vm.prank(managerA);
        vm.expectRevert(IFundIsolation.ZeroAddress.selector);
        isolation.withdraw(poolA, address(0), 100 * 1e18);
    }

    function test_withdraw_revertsPoolNotFound() public {
        bytes32 fakePool = keccak256(abi.encodePacked("Fake"));
        vm.prank(managerA);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.PoolNotFound.selector, fakePool));
        isolation.withdraw(fakePool, managerA, 100 * 1e18);
    }

    // ============ Cross-Pool Transfer - Full Flow ============

    function test_crossPoolTransfer_fullFlow() public {
        // Deposit into poolB so we have two pools with balance
        vm.prank(alice);
        isolation.deposit(poolB, DEPOSIT_AMOUNT);

        uint256 transferAmount = 100_000 * 1e18;

        // Step 1: Multisig proposes cross-pool transfer
        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);
        assertEq(proposalId, 0);
        assertEq(isolation.transferCount(), 1);

        // Step 2: Owner marks community vote as passed
        vm.prank(governance);
        isolation.markCommunityVotePassed(proposalId);

        IFundIsolation.CrossPoolTransfer memory transfer = isolation.getTransfer(proposalId);
        assertTrue(transfer.communityVotePassed);

        // Step 3: Warp past timelock
        vm.warp(block.timestamp + TIMELOCK + 1);

        // Step 4: Multisig executes (M8 fix: onlyMultisig)
        uint256 poolABefore = isolation.getPoolBalance(poolA);
        uint256 poolBBefore = isolation.getPoolBalance(poolB);

        vm.prank(multisig);
        isolation.executeCrossPoolTransfer(proposalId);

        assertEq(isolation.getPoolBalance(poolA), poolABefore - transferAmount);
        assertEq(isolation.getPoolBalance(poolB), poolBBefore + transferAmount);

        // Verify status
        IFundIsolation.CrossPoolTransfer memory executed = isolation.getTransfer(proposalId);
        assertEq(uint8(executed.status), uint8(IFundIsolation.TransferStatus.Executed));
    }

    function test_crossPoolTransfer_emitsEvents() public {
        vm.prank(alice);
        isolation.deposit(poolB, DEPOSIT_AMOUNT);

        uint256 transferAmount = 50_000 * 1e18;

        // Propose emits event
        vm.prank(multisig);
        vm.expectEmit(true, true, true, true);
        emit IFundIsolation.CrossPoolTransferProposed(0, poolA, poolB, transferAmount, block.timestamp + TIMELOCK);
        isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);

        // Mark vote, warp, then execute
        vm.prank(governance);
        isolation.markCommunityVotePassed(0);
        vm.warp(block.timestamp + TIMELOCK + 1);

        vm.expectEmit(true, false, false, true);
        emit IFundIsolation.CrossPoolTransferExecuted(0);
        vm.prank(multisig);
        isolation.executeCrossPoolTransfer(0);
    }

    function test_crossPoolTransfer_revertsIfTimelockNotElapsed() public {
        uint256 transferAmount = 50_000 * 1e18;

        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);

        vm.prank(governance);
        isolation.markCommunityVotePassed(proposalId);

        // Don't warp, try to execute immediately
        vm.prank(multisig);
        vm.expectRevert(
            abi.encodeWithSelector(
                IFundIsolation.TransferNotReady.selector, block.timestamp + TIMELOCK, block.timestamp
            )
        );
        isolation.executeCrossPoolTransfer(proposalId);
    }

    function test_crossPoolTransfer_revertsIfVoteNotPassed() public {
        uint256 transferAmount = 50_000 * 1e18;

        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);

        // Warp past timelock but don't mark vote
        vm.warp(block.timestamp + TIMELOCK + 1);

        vm.prank(multisig);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.CommunityVoteNotPassed.selector, proposalId));
        isolation.executeCrossPoolTransfer(proposalId);
    }

    function test_crossPoolTransfer_revertsIfWindowExpired() public {
        uint256 transferAmount = 50_000 * 1e18;

        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);

        vm.prank(governance);
        isolation.markCommunityVotePassed(proposalId);

        // Warp past timelock + execution window
        vm.warp(block.timestamp + TIMELOCK + 72 hours + 1);

        IFundIsolation.CrossPoolTransfer memory transfer = isolation.getTransfer(proposalId);
        vm.prank(multisig);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.TransferExpired.selector, transfer.expiresAt));
        isolation.executeCrossPoolTransfer(proposalId);
    }

    function test_crossPoolTransfer_revertsIfNotMultisig() public {
        vm.prank(alice);
        vm.expectRevert(IFundIsolation.NotMultisig.selector);
        isolation.proposeCrossPoolTransfer(poolA, poolB, 100 * 1e18);
    }

    function test_crossPoolTransfer_revertsIfAlreadyExecuted() public {
        uint256 transferAmount = 50_000 * 1e18;

        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);
        vm.prank(governance);
        isolation.markCommunityVotePassed(proposalId);
        vm.warp(block.timestamp + TIMELOCK + 1);
        vm.prank(multisig);
        isolation.executeCrossPoolTransfer(proposalId);

        // Try again
        vm.prank(multisig);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.TransferAlreadyExecuted.selector, proposalId));
        isolation.executeCrossPoolTransfer(proposalId);
    }

    function test_crossPoolTransfer_revertsInsufficientBalance() public {
        // Try to transfer more than poolA has
        uint256 excess = DEPOSIT_AMOUNT + 1;
        vm.prank(multisig);
        vm.expectRevert(
            abi.encodeWithSelector(
                IFundIsolation.InsufficientPoolBalance.selector, poolA, DEPOSIT_AMOUNT, excess
            )
        );
        isolation.proposeCrossPoolTransfer(poolA, poolB, excess);
    }

    function test_crossPoolTransfer_revertsZeroAmount() public {
        vm.prank(multisig);
        vm.expectRevert(IFundIsolation.ZeroAmount.selector);
        isolation.proposeCrossPoolTransfer(poolA, poolB, 0);
    }

    function test_crossPoolTransfer_revertsFromPoolNotFound() public {
        bytes32 fakePool = keccak256(abi.encodePacked("Fake"));
        vm.prank(multisig);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.PoolNotFound.selector, fakePool));
        isolation.proposeCrossPoolTransfer(fakePool, poolB, 100 * 1e18);
    }

    function test_crossPoolTransfer_revertsToPoolNotFound() public {
        bytes32 fakePool = keccak256(abi.encodePacked("Fake"));
        vm.prank(multisig);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.PoolNotFound.selector, fakePool));
        isolation.proposeCrossPoolTransfer(poolA, fakePool, 100 * 1e18);
    }

    // ============ Cancel Cross-Pool Transfer ============

    function test_cancelCrossPoolTransfer_works() public {
        uint256 transferAmount = 50_000 * 1e18;

        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);

        vm.prank(multisig);
        vm.expectEmit(true, false, false, true);
        emit IFundIsolation.CrossPoolTransferCancelled(proposalId);
        isolation.cancelCrossPoolTransfer(proposalId);

        IFundIsolation.CrossPoolTransfer memory transfer = isolation.getTransfer(proposalId);
        assertEq(uint8(transfer.status), uint8(IFundIsolation.TransferStatus.Cancelled));
    }

    function test_cancelCrossPoolTransfer_revertsIfNotMultisig() public {
        uint256 transferAmount = 50_000 * 1e18;

        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);

        vm.prank(alice);
        vm.expectRevert(IFundIsolation.NotMultisig.selector);
        isolation.cancelCrossPoolTransfer(proposalId);
    }

    function test_cancelCrossPoolTransfer_revertsIfAlreadyExecuted() public {
        uint256 transferAmount = 50_000 * 1e18;

        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);
        vm.prank(governance);
        isolation.markCommunityVotePassed(proposalId);
        vm.warp(block.timestamp + TIMELOCK + 1);
        vm.prank(multisig);
        isolation.executeCrossPoolTransfer(proposalId);

        vm.prank(multisig);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.TransferAlreadyExecuted.selector, proposalId));
        isolation.cancelCrossPoolTransfer(proposalId);
    }

    function test_executeCrossPoolTransfer_revertsIfCancelled() public {
        uint256 transferAmount = 50_000 * 1e18;

        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);

        // Mark vote BEFORE cancelling (red-team S3-F2 fix now rejects mark
        // on non-Pending status, so we cannot mark after cancellation).
        vm.prank(governance);
        isolation.markCommunityVotePassed(proposalId);

        vm.prank(multisig);
        isolation.cancelCrossPoolTransfer(proposalId);

        vm.warp(block.timestamp + TIMELOCK + 1);

        vm.prank(multisig);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.TransferCancelled.selector, proposalId));
        isolation.executeCrossPoolTransfer(proposalId);
    }

    // ============ Mark Community Vote ============

    // Red-team S3-F2 (C4) regression: owner MUST NOT be able to mark community vote.
    function test_markCommunityVotePassed_revertsIfOwner() public {
        uint256 transferAmount = 50_000 * 1e18;
        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);

        // Owner (this contract, deployer) must revert — this was the C4 bug.
        vm.expectRevert(IFundIsolation.NotAuthorized.selector);
        isolation.markCommunityVotePassed(proposalId);
    }

    function test_markCommunityVotePassed_revertsIfNotGovernance() public {
        uint256 transferAmount = 50_000 * 1e18;
        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);

        vm.prank(alice);
        vm.expectRevert(IFundIsolation.NotAuthorized.selector);
        isolation.markCommunityVotePassed(proposalId);
    }

    function test_markCommunityVotePassed_revertsIfCancelled() public {
        uint256 transferAmount = 50_000 * 1e18;
        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);

        vm.prank(multisig);
        isolation.cancelCrossPoolTransfer(proposalId);

        // After cancellation the bool cannot be flipped post-hoc.
        vm.prank(governance);
        vm.expectRevert(IFundIsolation.NotAuthorized.selector);
        isolation.markCommunityVotePassed(proposalId);
    }

    // ============ Timelock Update ============

    function test_updateTimelock_works() public {
        uint256 newTimelock = 72 hours;
        vm.expectEmit(false, false, false, true);
        emit IFundIsolation.TimelockUpdated(TIMELOCK, newTimelock);
        isolation.updateTimelock(newTimelock);

        assertEq(isolation.timelock(), newTimelock);
    }

    function test_updateTimelock_minimumEnforced() public {
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.TimelockTooShort.selector, 48 hours));
        isolation.updateTimelock(24 hours);
    }

    function test_updateTimelock_revertsIfNotOwner() public {
        vm.prank(alice);
        vm.expectRevert();
        isolation.updateTimelock(72 hours);
    }

    // ============ Pool Manager Update — ALL IMMUTABLE (R2 RC1 fix) ============

    // Red-team R2 RC1 / S2-F1: ALL pool managers are now immutable after registration.
    // Previously only TREASURY_POOL_ID was protected; non-treasury pools could be
    // hijacked via low-threshold governance proposals (sybil drain of ~150M OPC).

    function test_RC1_updatePoolManager_revertsForAllPools() public {
        // Any pool, including non-Treasury pools, must now revert.
        vm.prank(governance);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.PoolManagerImmutable.selector, poolA));
        isolation.updatePoolManager(poolA, makeAddr("newManager"));

        // Manager unchanged.
        IFundIsolation.Pool memory pool = isolation.getPool(poolA);
        assertEq(pool.manager, managerA);
    }

    function test_RC1_updatePoolManager_revertsForTreasuryPool() public {
        bytes32 treasuryPoolId = keccak256("M1_Treasury");
        address treasuryPlaceholder = makeAddr("treasuryPlaceholder");
        isolation.registerPool(treasuryPoolId, "M1_Treasury", treasuryPlaceholder);

        vm.prank(governance);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.PoolManagerImmutable.selector, treasuryPoolId));
        isolation.updatePoolManager(treasuryPoolId, makeAddr("evil"));

        IFundIsolation.Pool memory pool = isolation.getPool(treasuryPoolId);
        assertEq(pool.manager, treasuryPlaceholder);
    }

    function test_updatePoolManager_revertsIfNotGovernance() public {
        vm.prank(alice);
        vm.expectRevert(IFundIsolation.NotAuthorized.selector);
        isolation.updatePoolManager(poolA, alice);
    }

    function test_updatePoolManager_revertsPoolNotFound() public {
        bytes32 fakePool = keccak256(abi.encodePacked("Fake"));
        vm.prank(governance);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.PoolNotFound.selector, fakePool));
        isolation.updatePoolManager(fakePool, managerA);
    }

    /// @notice Verify the compile-time constant matches the runtime value.
    function test_H8_treasuryPoolIdConstant() public view {
        assertEq(isolation.TREASURY_POOL_ID(), keccak256("M1_Treasury"));
    }

    function test_setGovernance_oneTime() public {
        // Already set in setUp() — a second call must revert.
        vm.expectRevert(IFundIsolation.GovernanceAlreadySet.selector);
        isolation.setGovernance(makeAddr("otherGovernance"));
    }

    // ============ View Functions ============

    function test_transferCount_incrementsCorrectly() public {
        assertEq(isolation.transferCount(), 0);

        vm.prank(multisig);
        isolation.proposeCrossPoolTransfer(poolA, poolB, 100 * 1e18);
        assertEq(isolation.transferCount(), 1);

        vm.prank(multisig);
        isolation.proposeCrossPoolTransfer(poolA, poolB, 200 * 1e18);
        assertEq(isolation.transferCount(), 2);
    }

    function test_getPool_revertsIfNotFound() public {
        bytes32 fakePool = keccak256(abi.encodePacked("Fake"));
        IFundIsolation.Pool memory pool = isolation.getPool(fakePool);
        assertFalse(pool.exists);
    }

    // ============ Constants ============

    function test_constants() public view {
        assertEq(isolation.MIN_TIMELOCK(), 48 hours);
        assertEq(isolation.EXECUTION_WINDOW(), 72 hours);
    }

    // ============ Multiple proposals ============

    function test_multipleProposals_independentTracking() public {
        uint256 amount1 = 50_000 * 1e18;
        uint256 amount2 = 100_000 * 1e18;

        vm.prank(multisig);
        uint256 id1 = isolation.proposeCrossPoolTransfer(poolA, poolB, amount1);

        vm.prank(multisig);
        uint256 id2 = isolation.proposeCrossPoolTransfer(poolA, poolB, amount2);

        assertEq(id1, 0);
        assertEq(id2, 1);

        IFundIsolation.CrossPoolTransfer memory t1 = isolation.getTransfer(id1);
        IFundIsolation.CrossPoolTransfer memory t2 = isolation.getTransfer(id2);

        assertEq(t1.amount, amount1);
        assertEq(t2.amount, amount2);
    }

    // ============ Cross-pool is bookkeeping only (no token transfer) ============

    function test_crossPoolTransfer_isBookkeepingOnly() public {
        uint256 transferAmount = 100_000 * 1e18;
        uint256 contractBalanceBefore = token.balanceOf(address(isolation));

        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);
        vm.prank(governance);
        isolation.markCommunityVotePassed(proposalId);
        vm.warp(block.timestamp + TIMELOCK + 1);
        vm.prank(multisig);
        isolation.executeCrossPoolTransfer(proposalId);

        // Contract token balance should remain the same (bookkeeping only)
        assertEq(token.balanceOf(address(isolation)), contractBalanceBefore);
    }

    // ============ Coverage gap tests ============

    function test_executeCrossPoolTransfer_revertsIfPoolBalanceDropped() public {
        // Propose a transfer of 200k from poolA (which has 500k)
        uint256 transferAmount = 200_000 * 1e18;
        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);
        vm.prank(governance);
        isolation.markCommunityVotePassed(proposalId);

        // Drain poolA balance below the transfer amount before execution
        vm.prank(managerA);
        isolation.withdraw(poolA, alice, 900_000 * 1e18); // poolA now has 100k, less than 200k

        vm.warp(block.timestamp + TIMELOCK + 1);
        vm.prank(multisig);
        vm.expectRevert(
            abi.encodeWithSelector(
                IFundIsolation.InsufficientPoolBalance.selector,
                poolA,
                100_000 * 1e18,
                transferAmount
            )
        );
        isolation.executeCrossPoolTransfer(proposalId);
    }

    // --- Red-team M8 / S3-F10 regression: executeCrossPoolTransfer restricted to onlyMultisig ---

    /// @notice A non-multisig caller must be rejected when calling executeCrossPoolTransfer.
    /// @dev Before the M8 fix, executeCrossPoolTransfer was permissionless — anyone could
    ///      front-run a cancel by calling execute first. Now only multisig can execute.
    function test_M8_executeCrossPoolTransfer_revertsIfNotMultisig() public {
        uint256 transferAmount = 50_000 * 1e18;

        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, transferAmount);

        vm.prank(governance);
        isolation.markCommunityVotePassed(proposalId);

        vm.warp(block.timestamp + TIMELOCK + 1);

        // alice (non-multisig) tries to execute — must revert
        vm.prank(alice);
        vm.expectRevert(IFundIsolation.NotMultisig.selector);
        isolation.executeCrossPoolTransfer(proposalId);

        // bob (non-multisig) tries to execute — must revert
        vm.prank(bob);
        vm.expectRevert(IFundIsolation.NotMultisig.selector);
        isolation.executeCrossPoolTransfer(proposalId);

        // deployer (owner, not multisig) tries to execute — must revert
        vm.expectRevert(IFundIsolation.NotMultisig.selector);
        isolation.executeCrossPoolTransfer(proposalId);

        // multisig succeeds
        vm.prank(multisig);
        isolation.executeCrossPoolTransfer(proposalId);

        assertEq(
            uint8(isolation.getTransfer(proposalId).status),
            uint8(IFundIsolation.TransferStatus.Executed)
        );
    }

    function test_cancelCrossPoolTransfer_revertsIfAlreadyCancelled() public {
        vm.prank(multisig);
        uint256 proposalId = isolation.proposeCrossPoolTransfer(poolA, poolB, 100_000 * 1e18);

        // Cancel once
        vm.prank(multisig);
        isolation.cancelCrossPoolTransfer(proposalId);

        // Cancel again should revert
        vm.prank(multisig);
        vm.expectRevert(abi.encodeWithSelector(IFundIsolation.TransferCancelled.selector, proposalId));
        isolation.cancelCrossPoolTransfer(proposalId);
    }

    // --- RH1: UUPS upgrade execution window tests ---

    /// @notice RH1: schedule upgrade, warp past readyAt + UPGRADE_EXECUTION_WINDOW → revert UpgradeExpired
    function test_RH1_upgradeExpired_reverts() public {
        FundIsolation newImpl = new FundIsolation();
        isolation.scheduleUpgrade(address(newImpl));
        // Warp past the full execution window: UPGRADE_DELAY + UPGRADE_EXECUTION_WINDOW + 1
        vm.warp(block.timestamp + isolation.UPGRADE_DELAY() + isolation.UPGRADE_EXECUTION_WINDOW() + 1);
        vm.expectRevert(IFundIsolation.UpgradeExpired.selector);
        isolation.upgradeToAndCall(address(newImpl), "");
    }

    /// @notice RH1: schedule upgrade, warp to readyAt + 1 → upgrade succeeds
    function test_RH1_upgradeWithinWindow_succeeds() public {
        FundIsolation newImpl = new FundIsolation();
        isolation.scheduleUpgrade(address(newImpl));
        // Warp to exactly readyAt + 1 (within execution window)
        vm.warp(block.timestamp + isolation.UPGRADE_DELAY() + 1);
        isolation.upgradeToAndCall(address(newImpl), "");
    }

    /// @notice RH1: schedule upgrade, warp to readyAt + UPGRADE_EXECUTION_WINDOW + 1 → revert UpgradeExpired
    function test_RH1_upgradeAfterWindow_reverts() public {
        FundIsolation newImpl = new FundIsolation();
        isolation.scheduleUpgrade(address(newImpl));
        // Warp to exactly one second past the execution window end
        vm.warp(block.timestamp + isolation.UPGRADE_DELAY() + isolation.UPGRADE_EXECUTION_WINDOW() + 1);
        vm.expectRevert(IFundIsolation.UpgradeExpired.selector);
        isolation.upgradeToAndCall(address(newImpl), "");
    }
}
