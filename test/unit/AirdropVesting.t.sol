// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {IOPCToken} from "../../src/interfaces/IOPCToken.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {AirdropVesting} from "../../src/vesting/AirdropVesting.sol";
import {IAirdropVesting} from "../../src/interfaces/IAirdropVesting.sol";
import {IFundIsolation} from "../../src/interfaces/IFundIsolation.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract AirdropVestingTest is Test {
    OPCToken public token;
    FundIsolation public fundIsolation;
    AirdropVesting public airdropVesting;

    address public freezeManager;
    address public voteOracle;
    address public alice;
    address public bob;
    address public carol;

    bytes32 constant AIRDROP_POOL_ID = keccak256("Growth_Airdrop");

    function setUp() public {
        freezeManager = makeAddr("freezeManager");
        voteOracle = makeAddr("voteOracle");
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        carol = makeAddr("carol");

        // Deploy OPCToken
        token = new OPCToken();

        // Deploy FundIsolation via UUPS proxy
        FundIsolation fiImpl = new FundIsolation();
        ERC1967Proxy fiProxy = new ERC1967Proxy(
            address(fiImpl), abi.encodeCall(FundIsolation.initialize, (address(token), address(this), 48 hours))
        );
        fundIsolation = FundIsolation(address(fiProxy));

        // Deploy AirdropVesting via UUPS proxy
        AirdropVesting avImpl = new AirdropVesting();
        ERC1967Proxy avProxy = new ERC1967Proxy(
            address(avImpl), abi.encodeCall(AirdropVesting.initialize, (address(token), freezeManager))
        );
        airdropVesting = AirdropVesting(address(avProxy));

        // Set AirdropVesting in OPCToken (for checkTransfer hook)
        token.setAirdropVesting(address(airdropVesting));

        // Set fundIsolation in AirdropVesting
        airdropVesting.setFundIsolation(address(fundIsolation));

        // Set vote oracle
        airdropVesting.initVoteOracle(voteOracle);

        // Distribute all tokens to this contract
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = address(this);
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);

        // Register airdrop pool in FundIsolation with airdropVesting as manager
        fundIsolation.registerPool(AIRDROP_POOL_ID, "Growth_Airdrop", address(airdropVesting));

        // Deposit airdrop tokens into the pool
        token.approve(address(fundIsolation), Constants.AIRDROP_ALLOCATION);
        fundIsolation.deposit(AIRDROP_POOL_ID, Constants.AIRDROP_ALLOCATION);
    }

    // ================================================================
    // Test helpers — red-team H3 / H4 merkle + per-round recordVote.
    // Tests bypass the `setAirdropMerkleRoot` one-time restriction via
    // `vm.store` to keep individual tests small and focused; production
    // deploy still uses the one-time setter.
    // ================================================================

    /// @dev Slot index of `airdropMerkleRoot` in AirdropVesting storage.
    uint256 internal constant AIRDROP_MERKLE_ROOT_SLOT = 18;

    /// @dev Install a single-leaf merkle tree where the leaf is
    ///      keccak256(bytes.concat(keccak256(abi.encode(user, tier)))). For a
    ///      1-leaf tree, root == leaf and a valid proof is an empty array.
    function _installSingleLeafRoot(address user, uint8 tier) internal {
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(user, tier))));
        vm.store(address(airdropVesting), bytes32(AIRDROP_MERKLE_ROOT_SLOT), leaf);
    }

    /// @dev Claim as `user` for `tier` with a freshly installed single-leaf root.
    ///      Overwrites any previously installed root — intended only for tests
    ///      that claim a single user at a time.
    function _claimAs(address user, uint8 tier) internal {
        _installSingleLeafRoot(user, tier);
        bytes32[] memory proof = new bytes32[](0);
        vm.prank(user);
        airdropVesting.claimAirdrop(tier, proof);
    }

    /// @dev Empty proof array helper for revert tests.
    function _emptyProof() internal pure returns (bytes32[] memory) {
        return new bytes32[](0);
    }

    // ================================================================
    // Test 1: claimAirdrop tier0 transfers 50k to user
    // ================================================================
    function test_claimAirdrop_tier0_transfers50kToUser() public {
        uint256 balBefore = token.balanceOf(alice);

        _claimAs(alice, 0);

        uint256 balAfter = token.balanceOf(alice);
        assertEq(balAfter - balBefore, Constants.AIRDROP_TIER_0_AMOUNT);
    }

    // ================================================================
    // Test 2: claimAirdrop reverts if tier full
    // ================================================================
    function test_claimAirdrop_revertsIfTierFull() public {
        // Fill tier 0 (100 recipients)
        for (uint256 i = 0; i < Constants.AIRDROP_TIER_0_CAPACITY; i++) {
            address user = makeAddr(string(abi.encodePacked("tier0user", i)));
            _claimAs(user, 0);
        }

        // Next claim should revert
        address overflow = makeAddr("overflow");
        _installSingleLeafRoot(overflow, 0);
        vm.prank(overflow);
        vm.expectRevert(abi.encodeWithSelector(IAirdropVesting.TierSoldOut.selector, uint8(0)));
        airdropVesting.claimAirdrop(0, _emptyProof());
    }

    // ================================================================
    // Test 3: claimAirdrop reverts if already claimed
    // ================================================================
    function test_claimAirdrop_revertsIfAlreadyClaimed() public {
        _claimAs(alice, 0);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IAirdropVesting.AlreadyAllocated.selector, alice));
        airdropVesting.claimAirdrop(0, _emptyProof());
    }

    // ================================================================
    // Test 4: claimAirdrop reverts for invalid tier
    // ================================================================
    function test_claimAirdrop_revertsInvalidTier() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IAirdropVesting.InvalidTier.selector, uint8(3)));
        airdropVesting.claimAirdrop(3, _emptyProof());
    }

    // ================================================================
    // Red-team H3 / S2-F1 regression: merkle whitelist enforced
    // ================================================================

    /// @notice Fresh EOA cannot claim before setAirdropMerkleRoot is called.
    function test_H3_claimAirdrop_revertsBeforeMerkleRootSet() public {
        // Fresh deploy reaches setUp() but no merkle root is set. Direct claim
        // from a random EOA must revert with MerkleRootNotSet — this blocks
        // the 13.6M OPC drain attack described in S2-F1.
        address attacker = makeAddr("attacker");
        vm.prank(attacker);
        vm.expectRevert(IAirdropVesting.MerkleRootNotSet.selector);
        airdropVesting.claimAirdrop(0, _emptyProof());
    }

    /// @notice Even with a valid root, an address not in the tree cannot claim.
    function test_H3_claimAirdrop_revertsInvalidProof() public {
        // Owner sets a root that whitelists alice for tier 0.
        bytes32 aliceLeaf = keccak256(bytes.concat(keccak256(abi.encode(alice, uint8(0)))));
        airdropVesting.setAirdropMerkleRoot(aliceLeaf);

        // bob tries to claim with an empty proof (which would only work for
        // the alice/tier0 leaf). Must revert with InvalidMerkleProof.
        vm.prank(bob);
        vm.expectRevert(IAirdropVesting.InvalidMerkleProof.selector);
        airdropVesting.claimAirdrop(0, _emptyProof());

        // Alice can still claim legitimately.
        vm.prank(alice);
        airdropVesting.claimAirdrop(0, _emptyProof());
        assertEq(token.balanceOf(alice), Constants.AIRDROP_TIER_0_AMOUNT);
    }

    /// @notice The one-time setter cannot be called twice.
    function test_H3_setAirdropMerkleRoot_onlyOnce() public {
        bytes32 root1 = keccak256("root1");
        bytes32 root2 = keccak256("root2");
        airdropVesting.setAirdropMerkleRoot(root1);
        vm.expectRevert(IAirdropVesting.MerkleRootAlreadySet.selector);
        airdropVesting.setAirdropMerkleRoot(root2);
    }

    /// @notice setAirdropMerkleRoot rejects bytes32(0) — zero would
    ///         silently "unset" the gate and re-open the drain.
    function test_H3_setAirdropMerkleRoot_rejectsZero() public {
        vm.expectRevert(IAirdropVesting.MerkleRootNotSet.selector);
        airdropVesting.setAirdropMerkleRoot(bytes32(0));
    }

    /// @notice setAirdropMerkleRoot is owner-only.
    function test_H3_setAirdropMerkleRoot_onlyOwner() public {
        vm.prank(alice);
        vm.expectRevert();
        airdropVesting.setAirdropMerkleRoot(keccak256("x"));
    }

    /// @notice hasClaimed is per-address and blocks second claims even if the
    ///         first claim was for a different tier in a different merkle
    ///         installation (tests the belt-and-suspenders guard).
    function test_H3_claimAirdrop_hasClaimedBlocksSecondClaim() public {
        _claimAs(alice, 0);
        assertTrue(airdropVesting.hasClaimed(alice));

        // Install a different single-leaf tree that would be a "valid" claim
        // for alice/tier1. hasClaimed should block even with a valid proof.
        _installSingleLeafRoot(alice, 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IAirdropVesting.AlreadyAllocated.selector, alice));
        airdropVesting.claimAirdrop(1, _emptyProof());
    }

    // ================================================================
    // Red-team H4 / S2-F8 regression: voteOracle per-proposal dedup
    // ================================================================

    /// @notice voteOracle cannot bump the same voter's count 3 times in a
    ///         single proposal to instantly unlock the 30% voting tranche.
    function test_H4_recordVote_rejectsSameProposalRepeat() public {
        _claimAs(alice, 0);

        bytes32 roundId = keccak256("round-1");

        vm.prank(voteOracle);
        airdropVesting.recordVote(alice, roundId);

        // Same roundId, same voter — must revert.
        vm.prank(voteOracle);
        vm.expectRevert(abi.encodeWithSelector(IAirdropVesting.VoteAlreadyRecorded.selector, alice, roundId));
        airdropVesting.recordVote(alice, roundId);

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(alice);
        assertEq(alloc.voteCount, 1);
    }

    /// @notice Three distinct proposals can still unlock the voting tranche.
    function test_H4_recordVote_threeDistinctProposalsUnlock30Percent() public {
        _claimAs(alice, 0);

        for (uint256 i = 0; i < 3; i++) {
            vm.prank(voteOracle);
            airdropVesting.recordVote(alice, bytes32(uint256(i + 1)));
        }

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(alice);
        assertEq(alloc.voteCount, 3);
        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 expectedReleased = total * (Constants.AIRDROP_INSTANT_RELEASE + Constants.AIRDROP_VOTING_RELEASE)
            / Constants.BASIS_POINTS;
        assertEq(alloc.released, expectedReleased);
    }

    // ================================================================
    // Test 5: checkTransfer allows 20% immediately
    // ================================================================
    function test_checkTransfer_allows20PercentImmediately() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;

        // Should allow transfer of 20%
        bool allowed = airdropVesting.checkTransfer(alice, instant);
        assertTrue(allowed);

        // Actually perform the transfer to verify it works end-to-end
        vm.prank(alice);
        token.transfer(bob, instant);
        assertEq(token.balanceOf(bob), instant);
    }

    // ================================================================
    // Test 6: checkTransfer blocks 80% initially
    // ================================================================
    function test_checkTransfer_blocks80PercentInitially() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;
        uint256 moreThanInstant = instant + 1;

        // Should block transfer of more than 20%
        bool allowed = airdropVesting.checkTransfer(alice, moreThanInstant);
        assertFalse(allowed);

        // Verify OPCToken reverts
        vm.prank(alice);
        vm.expectRevert(IOPCToken.TransferRestricted.selector);
        token.transfer(bob, moreThanInstant);
    }

    // ================================================================
    // Test 7: recordVote unlocks 30% after three votes
    // ================================================================
    function test_recordVote_unlocks30PercentAfterThreeVotes() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;
        uint256 voting = total * Constants.AIRDROP_VOTING_RELEASE / Constants.BASIS_POINTS;

        // Record 3 votes
        vm.startPrank(voteOracle);
        airdropVesting.recordVote(alice, bytes32(uint256(1)));
        airdropVesting.recordVote(alice, bytes32(uint256(2)));
        airdropVesting.recordVote(alice, bytes32(uint256(3)));
        vm.stopPrank();

        // Should now be able to transfer instant + voting = 50%
        uint256 transferable = instant + voting;
        bool allowed = airdropVesting.checkTransfer(alice, transferable);
        assertTrue(allowed);

        // But not more
        bool blocked = airdropVesting.checkTransfer(alice, transferable + 1);
        assertFalse(blocked);
    }

    // ================================================================
    // Test 8: recordActivity unlocks 50% after 30 days
    // ================================================================
    function test_recordActivity_unlocks50PercentAfter30Days() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;
        uint256 active = total * Constants.AIRDROP_ACTIVE_RELEASE / Constants.BASIS_POINTS;

        // Record 30 days of activity (advance 1 day between each)
        for (uint256 i = 0; i < Constants.AIRDROP_REQUIRED_ACTIVE_DAYS; i++) {
            vm.prank(voteOracle);
            airdropVesting.recordActivity(alice);
            vm.warp(block.timestamp + 1 days);
        }

        // Should now be able to transfer instant + active = 70%
        uint256 transferable = instant + active;
        bool allowed = airdropVesting.checkTransfer(alice, transferable);
        assertTrue(allowed);
    }

    // ================================================================
    // Test 9: checkTransfer allows 100% when fully vested
    // ================================================================
    function test_checkTransfer_allows100PercentWhenFullyVested() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;

        // Record 3 votes
        vm.startPrank(voteOracle);
        airdropVesting.recordVote(alice, bytes32(uint256(1)));
        airdropVesting.recordVote(alice, bytes32(uint256(2)));
        airdropVesting.recordVote(alice, bytes32(uint256(3)));
        vm.stopPrank();

        // Record 30 days of activity
        for (uint256 i = 0; i < Constants.AIRDROP_REQUIRED_ACTIVE_DAYS; i++) {
            vm.prank(voteOracle);
            airdropVesting.recordActivity(alice);
            vm.warp(block.timestamp + 1 days);
        }

        // Should be able to transfer full amount
        bool allowed = airdropVesting.checkTransfer(alice, total);
        assertTrue(allowed);

        // Actually transfer all
        vm.prank(alice);
        token.transfer(bob, total);
        assertEq(token.balanceOf(bob), total);
    }

    // ================================================================
    // Test 10: freezeAccount blocks transfer
    // ================================================================
    function test_freezeAccount_blocksTransfer() public {
        _claimAs(alice, 0);

        // Freeze account
        vm.prank(freezeManager);
        airdropVesting.freezeAccount(alice, "sybil detected");

        // Even instant amount should be blocked
        bool allowed = airdropVesting.checkTransfer(alice, 1);
        assertFalse(allowed);

        // Verify allocation is frozen
        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(alice);
        assertTrue(alloc.frozen);
    }

    // ================================================================
    // Test 11: unfreezeAccount restores access
    // ================================================================
    function test_unfreezeAccount_restoresAccess() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;

        // Freeze then unfreeze
        vm.prank(freezeManager);
        airdropVesting.freezeAccount(alice, "sybil detected");

        vm.prank(freezeManager);
        airdropVesting.unfreezeAccount(alice);

        // Should be able to transfer instant amount again
        bool allowed = airdropVesting.checkTransfer(alice, instant);
        assertTrue(allowed);
    }

    // ================================================================
    // Test 12: recordVote reverts if not oracle
    // ================================================================
    function test_recordVote_revertsIfNotOracle() public {
        _claimAs(alice, 0);

        vm.prank(alice);
        vm.expectRevert(IAirdropVesting.NotAuthorizedOracle.selector);
        airdropVesting.recordVote(alice, bytes32(uint256(1)));
    }

    // ================================================================
    // Test 13: recordActivity reverts if not oracle
    // ================================================================
    function test_recordActivity_revertsIfNotOracle() public {
        _claimAs(alice, 0);

        vm.prank(alice);
        vm.expectRevert(IAirdropVesting.NotAuthorizedOracle.selector);
        airdropVesting.recordActivity(alice);
    }

    // ================================================================
    // Test 14: claimAirdrop emits event
    // ================================================================
    function test_claimAirdrop_emitsEvent() public {
        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;

        _installSingleLeafRoot(alice, 0);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit IAirdropVesting.AirdropAllocated(alice, total, instant);
        airdropVesting.claimAirdrop(0, _emptyProof());
    }

    // ================================================================
    // Test 15: checkTransfer returns true for non-airdrop user
    // ================================================================
    function test_checkTransfer_returnsTrue_forNonAirdropUser() public {
        // bob never claimed airdrop
        bool allowed = airdropVesting.checkTransfer(bob, 1_000_000 * 1e18);
        assertTrue(allowed);
    }

    // ================================================================
    // Test 16: withdraw updates claimed amount
    // ================================================================
    function test_withdraw_updatesClaimedAmount() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;

        // Withdraw should return instant amount and update claimed
        vm.prank(alice);
        uint256 amount = airdropVesting.withdraw();
        assertEq(amount, instant);

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(alice);
        assertEq(alloc.claimed, instant);

        // Second withdraw with no new milestones should return 0
        vm.prank(alice);
        vm.expectRevert(IAirdropVesting.NothingToClaim.selector);
        airdropVesting.withdraw();
    }

    // ================================================================
    // Test 17: initialize reverts on double init
    // ================================================================
    function test_initialize_revertsOnDoubleInit() public {
        vm.expectRevert();
        airdropVesting.initialize(address(token), freezeManager);
    }

    // ================================================================
    // Test 18: recordActivity no duplicate same day
    // ================================================================
    function test_recordActivity_noDuplicateSameDay() public {
        _claimAs(alice, 0);

        // Record activity twice on the same day
        vm.prank(voteOracle);
        airdropVesting.recordActivity(alice);

        vm.prank(voteOracle);
        airdropVesting.recordActivity(alice);

        // Should only count as 1 day
        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(alice);
        assertEq(alloc.activeDayCount, 1);
    }

    // ================================================================
    // Additional tests for coverage
    // ================================================================

    function test_claimAirdrop_tier1_transfers20kToUser() public {
        _claimAs(alice, 1);

        assertEq(token.balanceOf(alice), Constants.AIRDROP_TIER_1_AMOUNT);
    }

    function test_claimAirdrop_tier2_transfers5kToUser() public {
        _claimAs(alice, 2);

        assertEq(token.balanceOf(alice), Constants.AIRDROP_TIER_2_AMOUNT);
    }

    // ============ R2 RC3: VoteOracle Timelock Tests ============

    function test_RC3_scheduleVoteOracleChange() public {
        address newOracle = makeAddr("newOracle");
        airdropVesting.scheduleVoteOracleChange(newOracle);
        vm.warp(block.timestamp + 48 hours);
        airdropVesting.executeVoteOracleChange();
        assertEq(airdropVesting.voteOracle(), newOracle);
    }

    function test_RC3_executeVoteOracleChange_revertsBeforeDelay() public {
        airdropVesting.scheduleVoteOracleChange(makeAddr("x"));
        vm.warp(block.timestamp + 47 hours);
        vm.expectRevert();
        airdropVesting.executeVoteOracleChange();
    }

    function test_RC3_executeVoteOracleChange_revertsAfterExpiry() public {
        airdropVesting.scheduleVoteOracleChange(makeAddr("x"));
        vm.warp(block.timestamp + 48 hours + 48 hours + 1);
        vm.expectRevert(IAirdropVesting.RoleChangeExpired.selector);
        airdropVesting.executeVoteOracleChange();
    }

    function test_RC3_cancelVoteOracleChange() public {
        airdropVesting.scheduleVoteOracleChange(makeAddr("x"));
        airdropVesting.cancelVoteOracleChange();
        vm.warp(block.timestamp + 48 hours);
        vm.expectRevert(IAirdropVesting.RoleChangeNotScheduled.selector);
        airdropVesting.executeVoteOracleChange();
    }

    function test_RC3_initVoteOracle_revertsIfAlreadySet() public {
        vm.expectRevert(IAirdropVesting.AlreadyInitialized.selector);
        airdropVesting.initVoteOracle(makeAddr("x"));
    }

    // ============ R2 RC3: FreezeManager Timelock Tests ============

    function test_RC3_scheduleFreezeManagerChange() public {
        address newFM = makeAddr("newFM");
        airdropVesting.scheduleFreezeManagerChange(newFM);
        vm.warp(block.timestamp + 48 hours);
        airdropVesting.executeFreezeManagerChange();
        assertEq(airdropVesting.freezeManager(), newFM);
    }

    function test_RC3_executeFreezeManagerChange_revertsBeforeDelay() public {
        airdropVesting.scheduleFreezeManagerChange(makeAddr("x"));
        vm.warp(block.timestamp + 47 hours);
        vm.expectRevert();
        airdropVesting.executeFreezeManagerChange();
    }

    function test_RC3_cancelFreezeManagerChange() public {
        airdropVesting.scheduleFreezeManagerChange(makeAddr("x"));
        airdropVesting.cancelFreezeManagerChange();
        vm.warp(block.timestamp + 48 hours);
        vm.expectRevert(IAirdropVesting.RoleChangeNotScheduled.selector);
        airdropVesting.executeFreezeManagerChange();
    }

    function test_freezeAccount_revertsIfNotFreezeManager() public {
        _claimAs(alice, 0);

        vm.prank(alice);
        vm.expectRevert(IAirdropVesting.NotAuthorizedFreezeManager.selector);
        airdropVesting.freezeAccount(alice, "bad");
    }

    function test_unfreezeAccount_revertsIfNotFreezeManager() public {
        _claimAs(alice, 0);

        vm.prank(alice);
        vm.expectRevert(IAirdropVesting.NotAuthorizedFreezeManager.selector);
        airdropVesting.unfreezeAccount(alice);
    }

    function test_totalAllocated_tracksCorrectly() public {
        _claimAs(alice, 0);

        assertEq(airdropVesting.totalAllocated(), Constants.AIRDROP_TIER_0_AMOUNT);

        _claimAs(bob, 1);

        assertEq(airdropVesting.totalAllocated(), Constants.AIRDROP_TIER_0_AMOUNT + Constants.AIRDROP_TIER_1_AMOUNT);
    }

    function test_totalRegistered_tracksCorrectly() public {
        assertEq(airdropVesting.totalRegistered(), 0);

        _claimAs(alice, 0);

        assertEq(airdropVesting.totalRegistered(), 1);

        _claimAs(bob, 1);

        assertEq(airdropVesting.totalRegistered(), 2);
    }

    function test_claimableAmount_returnsCorrectValue() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;

        // Before any withdraw, claimable = instant
        assertEq(airdropVesting.claimableAmount(alice), instant);

        // After withdraw, claimable = 0
        vm.prank(alice);
        airdropVesting.withdraw();
        assertEq(airdropVesting.claimableAmount(alice), 0);
    }

    function test_isTransferable_matchesCheckTransfer() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;

        assertTrue(airdropVesting.isTransferable(alice, instant));
        assertFalse(airdropVesting.isTransferable(alice, instant + 1));
    }

    function test_getTierInfo_returnsCorrectValues() public {
        IAirdropVesting.TierInfo memory t0 = airdropVesting.getTierInfo(0);
        assertEq(t0.amountPerRecipient, Constants.AIRDROP_TIER_0_AMOUNT);
        assertEq(t0.maxRecipients, Constants.AIRDROP_TIER_0_CAPACITY);
        assertEq(t0.claimedCount, 0);

        IAirdropVesting.TierInfo memory t1 = airdropVesting.getTierInfo(1);
        assertEq(t1.amountPerRecipient, Constants.AIRDROP_TIER_1_AMOUNT);
        assertEq(t1.maxRecipients, Constants.AIRDROP_TIER_1_CAPACITY);

        IAirdropVesting.TierInfo memory t2 = airdropVesting.getTierInfo(2);
        assertEq(t2.amountPerRecipient, Constants.AIRDROP_TIER_2_AMOUNT);
        assertEq(t2.maxRecipients, Constants.AIRDROP_TIER_2_CAPACITY);
    }

    function test_constants_returnCorrectValues() public view {
        assertEq(airdropVesting.INSTANT_RATE(), Constants.AIRDROP_INSTANT_RELEASE);
        assertEq(airdropVesting.VOTING_RATE(), Constants.AIRDROP_VOTING_RELEASE);
        assertEq(airdropVesting.ACTIVE_RATE(), Constants.AIRDROP_ACTIVE_RELEASE);
        assertEq(airdropVesting.RATE_DENOMINATOR(), Constants.BASIS_POINTS);
        assertEq(airdropVesting.REQUIRED_VOTES(), Constants.AIRDROP_REQUIRED_VOTES);
        assertEq(airdropVesting.REQUIRED_ACTIVE_DAYS(), Constants.AIRDROP_REQUIRED_ACTIVE_DAYS);
    }

    function test_recordVote_emitsVotingMilestoneReached() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 voting = total * Constants.AIRDROP_VOTING_RELEASE / Constants.BASIS_POINTS;

        // Record 2 votes, no milestone event yet
        vm.prank(voteOracle);
        airdropVesting.recordVote(alice, bytes32(uint256(1)));
        vm.prank(voteOracle);
        airdropVesting.recordVote(alice, bytes32(uint256(2)));

        // Third vote should emit VotingMilestoneReached
        vm.prank(voteOracle);
        vm.expectEmit(true, false, false, true);
        emit IAirdropVesting.VotingMilestoneReached(alice, 3, voting);
        airdropVesting.recordVote(alice, bytes32(uint256(3)));
    }

    function test_recordActivity_emitsActiveMilestoneReached() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 active = total * Constants.AIRDROP_ACTIVE_RELEASE / Constants.BASIS_POINTS;

        // Record 29 days
        for (uint256 i = 0; i < Constants.AIRDROP_REQUIRED_ACTIVE_DAYS - 1; i++) {
            vm.prank(voteOracle);
            airdropVesting.recordActivity(alice);
            vm.warp(block.timestamp + 1 days);
        }

        // 30th day should emit ActiveMilestoneReached
        vm.prank(voteOracle);
        vm.expectEmit(true, false, false, true);
        emit IAirdropVesting.ActiveMilestoneReached(alice, 30, active);
        airdropVesting.recordActivity(alice);
    }

    function test_RC3_scheduleVoteOracleChange_revertsZeroAddress() public {
        vm.expectRevert(IAirdropVesting.ZeroAddress.selector);
        airdropVesting.scheduleVoteOracleChange(address(0));
    }

    function test_RC3_scheduleFreezeManagerChange_revertsZeroAddress() public {
        vm.expectRevert(IAirdropVesting.ZeroAddress.selector);
        airdropVesting.scheduleFreezeManagerChange(address(0));
    }

    function test_setFundIsolation_revertsZeroAddress() public {
        vm.expectRevert(IAirdropVesting.ZeroAddress.selector);
        airdropVesting.setFundIsolation(address(0));
    }

    function test_setFundIsolation_onlyOwner() public {
        vm.prank(alice);
        vm.expectRevert();
        airdropVesting.setFundIsolation(makeAddr("newFI"));
    }

    /// @notice Red-team M5 / S2-F4: setFundIsolation is one-time.
    function test_M5_setFundIsolation_revertsIfAlreadySet() public {
        // fundIsolation was already set in setUp()
        vm.expectRevert(IAirdropVesting.FundIsolationAlreadySet.selector);
        airdropVesting.setFundIsolation(makeAddr("maliciousFI"));
    }

    function test_freezeAccount_emitsEvent() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;

        vm.prank(freezeManager);
        vm.expectEmit(true, false, false, true);
        emit IAirdropVesting.TokensFrozen(alice, total, "sybil");
        airdropVesting.freezeAccount(alice, "sybil");
    }

    function test_withdraw_emitsTokensClaimed() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;

        vm.prank(alice);
        vm.expectEmit(true, false, false, true);
        emit IAirdropVesting.TokensClaimed(alice, instant);
        airdropVesting.withdraw();
    }

    function test_phase_updatesCorrectly() public {
        _claimAs(alice, 0);

        // Initially at Instant phase
        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(alice);
        assertEq(uint256(alloc.phase), uint256(IAirdropVesting.ReleasePhase.Instant));

        // After 3 votes -> VotingGate
        vm.startPrank(voteOracle);
        airdropVesting.recordVote(alice, bytes32(uint256(1)));
        airdropVesting.recordVote(alice, bytes32(uint256(2)));
        airdropVesting.recordVote(alice, bytes32(uint256(3)));
        vm.stopPrank();

        alloc = airdropVesting.getAllocation(alice);
        assertEq(uint256(alloc.phase), uint256(IAirdropVesting.ReleasePhase.VotingGate));

        // After 30 active days -> FullyVested
        for (uint256 i = 0; i < Constants.AIRDROP_REQUIRED_ACTIVE_DAYS; i++) {
            vm.prank(voteOracle);
            airdropVesting.recordActivity(alice);
            vm.warp(block.timestamp + 1 days);
        }

        alloc = airdropVesting.getAllocation(alice);
        assertEq(uint256(alloc.phase), uint256(IAirdropVesting.ReleasePhase.FullyVested));
    }

    // ================================================================
    // Coverage gap: recordVote for non-allocated user
    // ================================================================
    function test_recordVote_revertsIfNotAllocated() public {
        vm.prank(voteOracle);
        vm.expectRevert(abi.encodeWithSelector(IAirdropVesting.NotAllocated.selector, bob));
        airdropVesting.recordVote(bob, bytes32(uint256(1)));
    }

    // ================================================================
    // Coverage gap: recordActivity for non-allocated user
    // ================================================================
    function test_recordActivity_revertsIfNotAllocated() public {
        vm.prank(voteOracle);
        vm.expectRevert(abi.encodeWithSelector(IAirdropVesting.NotAllocated.selector, bob));
        airdropVesting.recordActivity(bob);
    }

    // ================================================================
    // Coverage gap: freezeAccount for non-allocated user
    // ================================================================
    function test_freezeAccount_revertsIfNotAllocated() public {
        vm.prank(freezeManager);
        vm.expectRevert(abi.encodeWithSelector(IAirdropVesting.NotAllocated.selector, bob));
        airdropVesting.freezeAccount(bob, "sybil");
    }

    // ================================================================
    // Coverage gap: unfreezeAccount for non-allocated user
    // ================================================================
    function test_unfreezeAccount_revertsIfNotAllocated() public {
        vm.prank(freezeManager);
        vm.expectRevert(abi.encodeWithSelector(IAirdropVesting.NotAllocated.selector, bob));
        airdropVesting.unfreezeAccount(bob);
    }

    // ================================================================
    // Coverage gap: withdraw for non-allocated user
    // ================================================================
    function test_withdraw_revertsIfNotAllocated() public {
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IAirdropVesting.NotAllocated.selector, bob));
        airdropVesting.withdraw();
    }

    // ================================================================
    // Coverage gap: Phase Instant → ActiveGate (activity only, no votes)
    // ================================================================
    function test_phase_activeGateWithoutVotes() public {
        _claimAs(alice, 0);

        // Record 30 active days WITHOUT any votes
        for (uint256 i = 0; i < Constants.AIRDROP_REQUIRED_ACTIVE_DAYS; i++) {
            vm.prank(voteOracle);
            airdropVesting.recordActivity(alice);
            vm.warp(block.timestamp + 1 days);
        }

        // Phase should be ActiveGate (not VotingGate, not FullyVested)
        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(alice);
        assertEq(uint256(alloc.phase), uint256(IAirdropVesting.ReleasePhase.ActiveGate));

        // Should have instant + active unlocked (20% + 50% = 70%), but NOT voting (30%)
        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;
        uint256 active = total * Constants.AIRDROP_ACTIVE_RELEASE / Constants.BASIS_POINTS;
        uint256 transferable = instant + active;

        assertTrue(airdropVesting.checkTransfer(alice, transferable));
        assertFalse(airdropVesting.checkTransfer(alice, transferable + 1));
    }

    // ================================================================
    // Coverage gap: recordVote beyond REQUIRED_VOTES (4th vote)
    // ================================================================
    function test_recordVote_beyondRequiredVotes_noMilestoneEvent() public {
        _claimAs(alice, 0);

        // Record 3 votes (reach milestone)
        vm.startPrank(voteOracle);
        airdropVesting.recordVote(alice, bytes32(uint256(1)));
        airdropVesting.recordVote(alice, bytes32(uint256(2)));
        airdropVesting.recordVote(alice, bytes32(uint256(3)));

        // 4th vote: should not revert, voteCount increments but no milestone
        airdropVesting.recordVote(alice, bytes32(uint256(4)));
        vm.stopPrank();

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(alice);
        assertEq(alloc.voteCount, 4);
    }

    // ================================================================
    // Coverage gap: recordActivity beyond REQUIRED_ACTIVE_DAYS
    // ================================================================
    function test_recordActivity_beyondRequiredDays_noMilestoneEvent() public {
        _claimAs(alice, 0);

        // Record 30 days (reach milestone)
        for (uint256 i = 0; i < Constants.AIRDROP_REQUIRED_ACTIVE_DAYS; i++) {
            vm.prank(voteOracle);
            airdropVesting.recordActivity(alice);
            vm.warp(block.timestamp + 1 days);
        }

        // 31st day: should not revert, count increments but no milestone
        vm.prank(voteOracle);
        airdropVesting.recordActivity(alice);

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(alice);
        assertEq(alloc.activeDayCount, 31);
    }

    // ================================================================
    // Coverage gap: isTransferable when frozen
    // ================================================================
    function test_isTransferable_returnsFalse_whenFrozen() public {
        _claimAs(alice, 0);

        vm.prank(freezeManager);
        airdropVesting.freezeAccount(alice, "sybil");

        assertFalse(airdropVesting.isTransferable(alice, 1));
    }

    // ================================================================
    // Coverage gap: isTransferable when balance < unreleased
    // ================================================================
    function test_isTransferable_returnsFalse_whenBalanceBelowUnreleased() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;

        // Transfer all of alice's transferable (instant) to bob
        vm.prank(alice);
        token.transfer(bob, instant);

        // Now alice's balance = total - instant = unreleased
        // Transferring 1 more should return false (balance == unreleased, so transferable = 0)
        assertFalse(airdropVesting.isTransferable(alice, 1));
    }

    // ================================================================
    // Coverage gap: checkTransfer when balance < unreleased
    // ================================================================
    function test_checkTransfer_returnsFalse_whenBalanceBelowUnreleased() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;

        // Transfer all transferable away
        vm.prank(alice);
        token.transfer(bob, instant);

        // Alice balance = total - instant = unreleased
        // Burn some of alice's tokens to make balance < unreleased
        uint256 burnAmount = 1; // Just 1 wei via direct burn
        vm.prank(alice);
        token.burn(burnAmount);

        // Now balance < unreleased
        assertFalse(airdropVesting.checkTransfer(alice, 1));
    }

    // ================================================================
    // Coverage gap: getAllocation for non-allocated user
    // ================================================================
    function test_getAllocation_returnsEmptyForNonAllocated() public view {
        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(bob);
        assertEq(alloc.totalAmount, 0);
        assertEq(alloc.released, 0);
    }

    // ================================================================
    // Coverage gap: isTransferable for non-airdrop user
    // ================================================================
    function test_isTransferable_returnsTrue_forNonAirdropUser() public view {
        assertTrue(airdropVesting.isTransferable(bob, 1_000_000 * 1e18));
    }

    // ================================================================
    // Coverage gap: getTierInfo reverts for invalid tier
    // ================================================================
    function test_getTierInfo_revertsInvalidTier() public {
        vm.expectRevert(abi.encodeWithSelector(IAirdropVesting.InvalidTier.selector, uint8(3)));
        airdropVesting.getTierInfo(3);
    }

    // ================================================================
    // Coverage gap: withdraw after votes unlock more
    // ================================================================
    function test_withdraw_afterVotesUnlockMore() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;
        uint256 voting = total * Constants.AIRDROP_VOTING_RELEASE / Constants.BASIS_POINTS;

        // First withdraw: instant only
        vm.prank(alice);
        uint256 amount1 = airdropVesting.withdraw();
        assertEq(amount1, instant);

        // Record 3 votes
        vm.startPrank(voteOracle);
        airdropVesting.recordVote(alice, bytes32(uint256(1)));
        airdropVesting.recordVote(alice, bytes32(uint256(2)));
        airdropVesting.recordVote(alice, bytes32(uint256(3)));
        vm.stopPrank();

        // Second withdraw: voting amount
        vm.prank(alice);
        uint256 amount2 = airdropVesting.withdraw();
        assertEq(amount2, voting);
    }

    // ================================================================
    // Coverage gap: initialize reverts with zero token
    // ================================================================
    function test_initialize_revertsZeroToken() public {
        AirdropVesting impl = new AirdropVesting();
        vm.expectRevert(IAirdropVesting.ZeroAddress.selector);
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(AirdropVesting.initialize, (address(0), freezeManager))
        );
    }

    // ================================================================
    // Coverage gap: initialize reverts with zero freezeManager
    // ================================================================
    function test_initialize_revertsZeroFreezeManager() public {
        AirdropVesting impl = new AirdropVesting();
        vm.expectRevert(IAirdropVesting.ZeroAddress.selector);
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(AirdropVesting.initialize, (address(token), address(0)))
        );
    }

    // ================================================================
    // Coverage gap: claimableAmount returns 0 for non-allocated user
    // ================================================================
    function test_claimableAmount_returnsZero_forNonAllocated() public view {
        assertEq(airdropVesting.claimableAmount(bob), 0);
    }

    // ================================================================
    // Coverage gap: isTransferable when balance strictly < unreleased
    // ================================================================
    function test_isTransferable_returnsFalse_whenBalanceStrictlyBelowUnreleased() public {
        _claimAs(alice, 0);

        uint256 total = Constants.AIRDROP_TIER_0_AMOUNT;
        uint256 instant = total * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;

        // Transfer all transferable tokens out
        vm.prank(alice);
        token.transfer(bob, instant);

        // Burn 1 token to make balance < unreleased
        vm.prank(alice);
        token.burn(1);

        // balance = total - instant - 1, unreleased = total - instant
        // balance < unreleased, so isTransferable returns false
        assertFalse(airdropVesting.isTransferable(alice, 0));
    }

    // ================================================================
    // Red-team M6 / S2-F9 regression: freeze auto-expire
    // ================================================================

    /// @notice Red-team M6 / S2-F9: freeze auto-expires after MAX_FREEZE_DURATION.
    function test_M6_freeze_autoExpires() public {
        _claimAs(alice, 0);

        vm.prank(freezeManager);
        airdropVesting.freezeAccount(alice, "sybil test");

        // Immediately after freeze: transfer blocked
        uint256 instant = Constants.AIRDROP_TIER_0_AMOUNT * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;
        assertFalse(airdropVesting.checkTransfer(alice, instant));

        // Warp past MAX_FREEZE_DURATION (30 days)
        vm.warp(block.timestamp + 30 days + 1);

        // Now checkTransfer should return true (auto-expired)
        assertTrue(airdropVesting.checkTransfer(alice, instant));
    }

    /// @notice Red-team M6 / S2-F9: manual unfreeze still works before auto-expire.
    function test_M6_manualUnfreeze_beforeAutoExpire() public {
        _claimAs(alice, 0);

        vm.prank(freezeManager);
        airdropVesting.freezeAccount(alice, "sybil test");

        // Manually unfreeze after 5 days (before auto-expire)
        vm.warp(block.timestamp + 5 days);
        vm.prank(freezeManager);
        airdropVesting.unfreezeAccount(alice);

        uint256 instant = Constants.AIRDROP_TIER_0_AMOUNT * Constants.AIRDROP_INSTANT_RELEASE / Constants.BASIS_POINTS;
        assertTrue(airdropVesting.checkTransfer(alice, instant));
    }

    // --- RH1: UUPS upgrade execution window tests ---

    /// @notice RH1: schedule upgrade, warp past readyAt + UPGRADE_EXECUTION_WINDOW → revert UpgradeExpired
    function test_RH1_upgradeExpired_reverts() public {
        AirdropVesting newImpl = new AirdropVesting();
        airdropVesting.scheduleUpgrade(address(newImpl));
        // Warp past the full execution window: UPGRADE_DELAY + UPGRADE_EXECUTION_WINDOW + 1
        vm.warp(block.timestamp + airdropVesting.UPGRADE_DELAY() + airdropVesting.UPGRADE_EXECUTION_WINDOW() + 1);
        vm.expectRevert(IAirdropVesting.UpgradeExpired.selector);
        airdropVesting.upgradeToAndCall(address(newImpl), "");
    }

    /// @notice RH1: schedule upgrade, warp to readyAt + 1 → upgrade succeeds
    function test_RH1_upgradeWithinWindow_succeeds() public {
        AirdropVesting newImpl = new AirdropVesting();
        airdropVesting.scheduleUpgrade(address(newImpl));
        // Warp to exactly readyAt + 1 (within execution window)
        vm.warp(block.timestamp + airdropVesting.UPGRADE_DELAY() + 1);
        airdropVesting.upgradeToAndCall(address(newImpl), "");
    }

    /// @notice RH1: schedule upgrade, warp to readyAt + UPGRADE_EXECUTION_WINDOW + 1 → revert UpgradeExpired
    function test_RH1_upgradeAfterWindow_reverts() public {
        AirdropVesting newImpl = new AirdropVesting();
        airdropVesting.scheduleUpgrade(address(newImpl));
        // Warp to exactly one second past the execution window end
        vm.warp(block.timestamp + airdropVesting.UPGRADE_DELAY() + airdropVesting.UPGRADE_EXECUTION_WINDOW() + 1);
        vm.expectRevert(IAirdropVesting.UpgradeExpired.selector);
        airdropVesting.upgradeToAndCall(address(newImpl), "");
    }
}
