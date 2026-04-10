// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {OPCToken} from "../../src/token/OPCToken.sol";
import {ManualPriceOracle} from "../../src/oracle/ManualPriceOracle.sol";
import {FounderVesting} from "../../src/vesting/FounderVesting.sol";
import {FounderFee} from "../../src/fee/FounderFee.sol";
import {BurnManager} from "../../src/burn/BurnManager.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {Treasury} from "../../src/treasury/Treasury.sol";
import {AirdropVesting} from "../../src/vesting/AirdropVesting.sol";
import {LiquidityVesting} from "../../src/vesting/LiquidityVesting.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {IAirdropVesting} from "../../src/interfaces/IAirdropVesting.sol";
import {IBurnManager} from "../../src/interfaces/IBurnManager.sol";
import {IOPCToken} from "../../src/interfaces/IOPCToken.sol";
import {IFounderVesting} from "../../src/interfaces/IFounderVesting.sol";
import {IFundIsolation} from "../../src/interfaces/IFundIsolation.sol";
import {ITreasury} from "../../src/interfaces/ITreasury.sol";

/// @title M1Integration - Integration tests for all M1 cross-contract interactions
/// @notice Validates the full deployment flow, fee/burn pipeline, airdrop vesting lifecycle,
///         founder vesting, cross-pool transfers, treasury spending, and burn tier transitions.
contract M1Integration is Test {
    // ============ Contracts ============
    OPCToken public opcToken;
    ManualPriceOracle public priceOracle;
    FounderVesting public founderVesting;
    FounderFee public founderFee;
    BurnManager public burnManager;
    FundIsolation public fundIsolation;
    Treasury public treasury;
    AirdropVesting public airdropVesting;
    LiquidityVesting public liquidityVesting;

    // ============ Actors ============
    address public deployer;
    address public founderColdWallet;
    address public founderHotWallet;
    address public multisig;
    address public alice;
    address public bob;
    address public signer1;
    address public signer2;
    address public voteOracle;
    address public governance; // stub governance for C3+C4 gating

    // ============ Pool IDs ============
    bytes32 public constant TREASURY_POOL_ID = keccak256(abi.encodePacked("M1_Treasury"));
    bytes32 public constant AIRDROP_POOL_ID = keccak256(abi.encodePacked("Growth_Airdrop"));
    bytes32 public constant PROMOTION_POOL_ID = keccak256(abi.encodePacked("Growth_Promotion"));
    bytes32 public constant MARKETING_POOL_ID = keccak256(abi.encodePacked("Growth_Marketing"));
    bytes32 public constant LIQUIDITY_POOL_ID = keccak256(abi.encodePacked("Liquidity_Pool"));
    bytes32 public constant RESERVE_POOL_ID = keccak256(abi.encodePacked("Reserve_Pool"));

    // ============ Constants ============
    uint256 public constant DEPLOYER_POOL_AMOUNT = Constants.TREASURY_ALLOCATION + Constants.AIRDROP_ALLOCATION
        + Constants.PROMOTION_ALLOCATION + Constants.MARKETING_ALLOCATION + Constants.LIQUIDITY_SEED_ALLOCATION
        + Constants.RESERVE_ALLOCATION;

    function setUp() public {
        deployer = address(this);
        founderColdWallet = makeAddr("founderColdWallet");
        founderHotWallet = makeAddr("founderHotWallet");
        multisig = makeAddr("multisig");
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        signer1 = makeAddr("signer1");
        signer2 = makeAddr("signer2");
        voteOracle = makeAddr("voteOracle");
        governance = makeAddr("governance");

        // --- 1. Deploy OPCToken ---
        opcToken = new OPCToken();

        // --- 2. Deploy ManualPriceOracle ---
        priceOracle = new ManualPriceOracle(multisig, Constants.INITIAL_OPC_PRICE, 86_400);

        // --- 3. Deploy FounderVesting (1y cliff + 1y linear) ---
        founderVesting = new FounderVesting(address(opcToken), founderColdWallet, 365 days, 365 days);

        // --- 4. Deploy FounderFee ---
        founderFee = new FounderFee(address(opcToken), founderHotWallet);

        // --- 5. Deploy BurnManager (UUPS proxy) ---
        {
            BurnManager burnImpl = new BurnManager();
            bytes memory initData = abi.encodeCall(BurnManager.initialize, (address(opcToken)));
            ERC1967Proxy proxy = new ERC1967Proxy(address(burnImpl), initData);
            burnManager = BurnManager(address(proxy));
        }

        // --- 6. Deploy FundIsolation (UUPS proxy) ---
        {
            FundIsolation fiImpl = new FundIsolation();
            bytes memory initData = abi.encodeCall(FundIsolation.initialize, (address(opcToken), multisig, 48 hours));
            ERC1967Proxy proxy = new ERC1967Proxy(address(fiImpl), initData);
            fundIsolation = FundIsolation(address(proxy));
        }

        // --- 7. Deploy Treasury (UUPS proxy) ---
        {
            Treasury tImpl = new Treasury();
            address[] memory signers = new address[](2);
            signers[0] = signer1;
            signers[1] = signer2;
            bytes memory initData =
                abi.encodeCall(Treasury.initialize, (address(opcToken), address(fundIsolation), signers, 2));
            ERC1967Proxy proxy = new ERC1967Proxy(address(tImpl), initData);
            treasury = Treasury(address(proxy));
        }

        // --- 8. Deploy AirdropVesting (UUPS proxy) ---
        {
            AirdropVesting avImpl = new AirdropVesting();
            bytes memory initData = abi.encodeCall(AirdropVesting.initialize, (address(opcToken), multisig));
            ERC1967Proxy proxy = new ERC1967Proxy(address(avImpl), initData);
            airdropVesting = AirdropVesting(address(proxy));
        }

        // --- 9. Deploy LiquidityVesting (immutable, 6m cliff + 12m linear) ---
        liquidityVesting = new LiquidityVesting(address(opcToken), multisig, 180 days, 365 days);

        // --- 10. Configure OPCToken ---
        opcToken.setBurnManager(address(burnManager));
        opcToken.setAirdropVesting(address(airdropVesting));

        // --- 11. Configure AirdropVesting ---
        airdropVesting.setFundIsolation(address(fundIsolation));
        airdropVesting.setVoteOracle(voteOracle);

        // --- 12. Distribute 1B OPC ---
        address[] memory recipients = new address[](3);
        uint256[] memory amounts = new uint256[](3);

        recipients[0] = address(founderVesting);
        amounts[0] = Constants.FOUNDER_ALLOCATION;

        recipients[1] = deployer;
        amounts[1] = DEPLOYER_POOL_AMOUNT;

        recipients[2] = address(liquidityVesting);
        amounts[2] = Constants.LIQUIDITY_VESTING_ALLOCATION;

        opcToken.distributeTo(recipients, amounts);

        // --- 13. Register pools and deposit ---
        opcToken.approve(address(fundIsolation), DEPLOYER_POOL_AMOUNT);

        _registerPoolAndDeposit("M1_Treasury", address(treasury), Constants.TREASURY_ALLOCATION);
        _registerPoolAndDeposit("Growth_Airdrop", address(airdropVesting), Constants.AIRDROP_ALLOCATION);
        _registerPoolAndDeposit("Growth_Promotion", multisig, Constants.PROMOTION_ALLOCATION);
        _registerPoolAndDeposit("Growth_Marketing", multisig, Constants.MARKETING_ALLOCATION);
        _registerPoolAndDeposit("Liquidity_Pool", multisig, Constants.LIQUIDITY_SEED_ALLOCATION);
        _registerPoolAndDeposit("Reserve_Pool", multisig, Constants.RESERVE_ALLOCATION);

        // --- 14. Wire a stub governance for C3+C4 gated ops ---
        fundIsolation.setGovernance(governance);
    }

    // ============ Helpers ============

    function _registerPoolAndDeposit(string memory name, address manager, uint256 amount) internal {
        bytes32 poolId = keccak256(abi.encodePacked(name));
        fundIsolation.registerPool(poolId, name, manager);
        fundIsolation.deposit(poolId, amount);
    }

    // --- Merkle helpers for AirdropVesting claim API ---
    uint256 internal constant AIRDROP_MERKLE_ROOT_SLOT = 18;

    function _installSingleLeafRoot(address user, uint8 tier) internal {
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(user, tier))));
        vm.store(address(airdropVesting), bytes32(AIRDROP_MERKLE_ROOT_SLOT), leaf);
    }

    function _emptyProof() internal pure returns (bytes32[] memory) {
        return new bytes32[](0);
    }

    function _claimAs(address user, uint8 tier) internal {
        _installSingleLeafRoot(user, tier);
        bytes32[] memory proof = new bytes32[](0);
        vm.prank(user);
        airdropVesting.claimAirdrop(tier, proof);
    }

    // ====================================================================
    // Test 1: Full Deployment Flow
    // ====================================================================

    /// @notice Deploy ALL contracts, distribute 1B tokens, register pools, verify every balance
    function test_fullDeploymentFlow() public view {
        // Verify total supply = 1B
        assertEq(opcToken.totalSupply(), Constants.TOTAL_SUPPLY, "Total supply should be 1B");

        // Verify FounderVesting received 100M
        assertEq(
            opcToken.balanceOf(address(founderVesting)),
            Constants.FOUNDER_ALLOCATION,
            "FounderVesting should hold 100M"
        );

        // Verify LiquidityVesting received 135M
        assertEq(
            opcToken.balanceOf(address(liquidityVesting)),
            Constants.LIQUIDITY_VESTING_ALLOCATION,
            "LiquidityVesting should hold 135M"
        );

        // Verify deployer transferred all pool tokens into FundIsolation
        assertEq(opcToken.balanceOf(deployer), 0, "Deployer should have 0 tokens after deposits");

        // Verify FundIsolation holds the aggregate pool tokens
        assertEq(
            opcToken.balanceOf(address(fundIsolation)),
            DEPLOYER_POOL_AMOUNT,
            "FundIsolation should hold all pool tokens"
        );

        // Verify individual pool balances in FundIsolation
        assertEq(fundIsolation.getPoolBalance(TREASURY_POOL_ID), Constants.TREASURY_ALLOCATION, "Treasury pool = 300M");
        assertEq(fundIsolation.getPoolBalance(AIRDROP_POOL_ID), Constants.AIRDROP_ALLOCATION, "Airdrop pool = 150M");
        assertEq(
            fundIsolation.getPoolBalance(PROMOTION_POOL_ID), Constants.PROMOTION_ALLOCATION, "Promotion pool = 50M"
        );
        assertEq(
            fundIsolation.getPoolBalance(MARKETING_POOL_ID), Constants.MARKETING_ALLOCATION, "Marketing pool = 50M"
        );
        assertEq(
            fundIsolation.getPoolBalance(LIQUIDITY_POOL_ID),
            Constants.LIQUIDITY_SEED_ALLOCATION,
            "Liquidity pool = 15M"
        );
        assertEq(fundIsolation.getPoolBalance(RESERVE_POOL_ID), Constants.RESERVE_ALLOCATION, "Reserve pool = 200M");

        // Verify sum: FounderVesting + LiquidityVesting + FundIsolation = 1B
        uint256 total = opcToken.balanceOf(address(founderVesting)) + opcToken.balanceOf(address(liquidityVesting))
            + opcToken.balanceOf(address(fundIsolation));
        assertEq(total, Constants.TOTAL_SUPPLY, "Sum of all holdings should equal 1B");

        // Verify contract configuration
        assertEq(opcToken.burnManager(), address(burnManager), "BurnManager should be configured");
        assertEq(opcToken.airdropVesting(), address(airdropVesting), "AirdropVesting should be configured");
        assertEq(airdropVesting.fundIsolation(), address(fundIsolation), "AirdropVesting FundIsolation set");
        assertEq(airdropVesting.voteOracle(), voteOracle, "AirdropVesting VoteOracle set");
    }

    // ====================================================================
    // Test 2: Fee Flow — Burn then Founder
    // ====================================================================

    /// @notice BurnManager.burnFee burns a portion, then remaining goes to FounderFee, then withdrawn
    function test_feeFlowBurnThenFounder() public {
        uint256 feeAmount = 100_000 * 1e18;

        // Give alice tokens from the promotion pool (multisig is manager)
        vm.prank(multisig);
        fundIsolation.withdraw(PROMOTION_POOL_ID, alice, feeAmount);
        assertEq(opcToken.balanceOf(alice), feeAmount, "Alice should have feeAmount tokens");

        // Step 1: Alice approves BurnManager to pull tokens for burn
        vm.prank(alice);
        opcToken.approve(address(burnManager), feeAmount);

        // Step 2: BurnManager.burnFee — at Tier 0 (circ > 900M), burn rate = 10%
        uint256 burnRate = burnManager.getCurrentBurnRate();
        assertEq(burnRate, Constants.BURN_RATE_TIER_0, "Should be Tier 0 burn rate (10%)");

        uint256 expectedBurn = (feeAmount * burnRate) / 10_000;
        uint256 expectedRemaining = feeAmount - expectedBurn;

        // Red-team S1-F1 fix: burnFee caller must be `from` itself (or authorized feeRouter).
        vm.prank(alice);
        uint256 remaining = burnManager.burnFee(alice, feeAmount);
        assertEq(remaining, expectedRemaining, "Remaining after burn should match");

        // Verify burn was sent to dead address
        assertEq(
            opcToken.balanceOf(Constants.BURN_ADDRESS), expectedBurn, "Dead address should hold burned tokens"
        );
        assertEq(opcToken.totalBurned(), expectedBurn, "totalBurned should track burned amount");
        assertEq(opcToken.balanceOf(alice), expectedRemaining, "Alice should hold remaining tokens");

        // Step 3: Alice approves FounderFee and sends remaining as fee
        vm.prank(alice);
        opcToken.approve(address(founderFee), expectedRemaining);

        bytes32 source = keccak256("Integration_Test");
        vm.prank(alice);
        uint256 founderAmount = founderFee.receiveFee(expectedRemaining, source);

        // FounderFee takes 0.5% of the total fee parameter
        uint256 expectedFounderAmount = (expectedRemaining * 50) / 10_000;
        assertEq(founderAmount, expectedFounderAmount, "FounderFee should take 0.5%");
        assertEq(founderFee.totalReceived(), expectedFounderAmount, "totalReceived tracks cumulative fees");
        assertEq(founderFee.feeBySource(source), expectedFounderAmount, "Fee by source should match");

        // Step 4: Anyone calls FounderFee.withdraw -> tokens go to founderHotWallet
        uint256 hotWalletBefore = opcToken.balanceOf(founderHotWallet);
        founderFee.withdraw();

        assertEq(
            opcToken.balanceOf(founderHotWallet),
            hotWalletBefore + expectedFounderAmount,
            "founderHotWallet should receive withdrawn fees"
        );
        assertEq(opcToken.balanceOf(address(founderFee)), 0, "FounderFee contract should be empty after withdraw");
    }

    // ====================================================================
    // Test 3: Airdrop Claim and Vesting Restriction
    // ====================================================================

    /// @notice Alice claims Tier 0 airdrop, tests progressive release via voting and activity milestones
    function test_airdropClaimAndVestingRestriction() public {
        uint256 tierAmount = Constants.AIRDROP_TIER_0_AMOUNT; // 50_000 * 1e18
        uint256 instantAmount = (tierAmount * Constants.AIRDROP_INSTANT_RELEASE) / Constants.BASIS_POINTS; // 20% = 10k
        uint256 votingAmount = (tierAmount * Constants.AIRDROP_VOTING_RELEASE) / Constants.BASIS_POINTS; // 30% = 15k
        uint256 activeAmount = tierAmount - instantAmount - votingAmount; // 50% = 25k

        // Step 1: Alice claims Tier 0 airdrop
        _claimAs(alice, 0);

        // Verify alice received full 50k tokens in wallet
        assertEq(opcToken.balanceOf(alice), tierAmount, "Alice should have 50k OPC after claim");

        // Step 2: Alice can transfer 20% (instant release = 10k)
        vm.prank(alice);
        opcToken.transfer(bob, instantAmount);
        assertEq(opcToken.balanceOf(bob), instantAmount, "Bob should receive 10k from Alice");

        // Step 3: Alice CANNOT transfer more than remaining released amount
        // Alice has 40k remaining, but only 0 is released beyond what was already counted as instant
        uint256 aliceBalance = opcToken.balanceOf(alice);
        assertEq(aliceBalance, tierAmount - instantAmount, "Alice should have 40k remaining");

        // Try to transfer any of the remaining 40k — should fail (0 additional released)
        vm.prank(alice);
        vm.expectRevert(IOPCToken.TransferRestricted.selector);
        opcToken.transfer(bob, 1);

        // Step 4: VoteOracle records 3 votes -> +30% (15k) released
        for (uint256 i; i < Constants.AIRDROP_REQUIRED_VOTES; ++i) {
            vm.prank(voteOracle);
            airdropVesting.recordVote(alice, bytes32(uint256(i + 1)));
        }

        // Now alice has instant (10k) + voting (15k) = 25k released of 50k total
        // Alice currently holds 40k. Unreleased = 50k - 25k = 25k. Transferable = 40k - 25k = 15k.
        vm.prank(alice);
        opcToken.transfer(bob, votingAmount); // transfer 15k
        assertEq(opcToken.balanceOf(alice), aliceBalance - votingAmount, "Alice transfers 15k after voting gate");

        // Verify alice cannot transfer more
        vm.prank(alice);
        vm.expectRevert(IOPCToken.TransferRestricted.selector);
        opcToken.transfer(bob, 1);

        // Step 5: VoteOracle records 30 unique active days -> +50% (25k) released
        uint256 startTime = block.timestamp;
        for (uint256 i; i < Constants.AIRDROP_REQUIRED_ACTIVE_DAYS; ++i) {
            vm.warp(startTime + (i + 1) * 1 days);
            vm.prank(voteOracle);
            airdropVesting.recordActivity(alice);
        }

        // Now fully vested: all 50k released. Alice holds 25k, all transferable.
        uint256 aliceBalanceNow = opcToken.balanceOf(alice);
        assertEq(aliceBalanceNow, activeAmount, "Alice should hold 25k (the active portion)");

        // Alice can transfer all remaining
        vm.prank(alice);
        opcToken.transfer(bob, aliceBalanceNow);
        assertEq(opcToken.balanceOf(alice), 0, "Alice should have 0 after full transfer");
        assertEq(opcToken.balanceOf(bob), tierAmount, "Bob should have received all 50k total");
    }

    // ====================================================================
    // Test 4: Founder Vesting Full Cycle
    // ====================================================================

    /// @notice FounderVesting: before cliff -> revert, at cliff -> partial, past vesting end -> all
    function test_founderVestingFullCycle() public {
        uint256 allocation = Constants.FOUNDER_ALLOCATION; // 100M
        assertEq(opcToken.balanceOf(address(founderVesting)), allocation, "FounderVesting should hold 100M");

        // Before cliff: release should revert
        vm.expectRevert(
            abi.encodeWithSelector(
                IFounderVesting.CliffNotReached.selector, founderVesting.cliffEnd(), block.timestamp
            )
        );
        vm.prank(founderColdWallet);
        founderVesting.release();

        // Warp to cliff end (1 year) -> partial release
        vm.warp(founderVesting.cliffEnd());

        // At exactly cliff end, elapsed = 0 in the linear portion, so releasable should be 0
        uint256 releasable = founderVesting.computeReleasable();
        assertEq(releasable, 0, "At cliff end exactly, nothing vested in linear period");

        // Warp halfway through the vesting period (6 months after cliff)
        uint256 halfVesting = founderVesting.cliffEnd() + 182.5 days;
        vm.warp(halfVesting);

        releasable = founderVesting.computeReleasable();
        assertTrue(releasable > 0, "Should have partial release after cliff");

        vm.prank(founderColdWallet);
        founderVesting.release();

        uint256 firstRelease = founderVesting.released();
        assertTrue(firstRelease > 0, "Some tokens released");
        assertEq(opcToken.balanceOf(founderColdWallet), firstRelease, "Cold wallet received released tokens");

        // Warp past vesting end -> release all remaining
        vm.warp(founderVesting.vestingEnd() + 1);

        vm.prank(founderColdWallet);
        founderVesting.release();

        assertEq(founderVesting.released(), allocation, "All 100M should be released");
        assertEq(opcToken.balanceOf(founderColdWallet), allocation, "Cold wallet should hold full 100M");
        assertEq(opcToken.balanceOf(address(founderVesting)), 0, "FounderVesting should be empty");
    }

    // ====================================================================
    // Test 5: Cross-Pool Transfer Full Flow
    // ====================================================================

    /// @notice FundIsolation cross-pool transfer: propose -> vote -> timelock -> execute
    function test_crossPoolTransferFullFlow() public {
        uint256 transferAmount = 10_000_000 * 1e18; // 10M

        uint256 promotionBefore = fundIsolation.getPoolBalance(PROMOTION_POOL_ID);
        uint256 marketingBefore = fundIsolation.getPoolBalance(MARKETING_POOL_ID);

        // Step 1: Multisig proposes cross-pool transfer (Promotion -> Marketing)
        vm.prank(multisig);
        uint256 proposalId =
            fundIsolation.proposeCrossPoolTransfer(PROMOTION_POOL_ID, MARKETING_POOL_ID, transferAmount);
        assertEq(proposalId, 0, "First proposal should have ID 0");

        // Step 2: Governance marks community vote passed (red-team C4 fix)
        vm.prank(governance);
        fundIsolation.markCommunityVotePassed(proposalId);

        IFundIsolation.CrossPoolTransfer memory transfer = fundIsolation.getTransfer(proposalId);
        assertTrue(transfer.communityVotePassed, "Community vote should be marked passed");

        // Step 3: Cannot execute before timelock
        vm.prank(multisig);
        vm.expectRevert(
            abi.encodeWithSelector(IFundIsolation.TransferNotReady.selector, transfer.executeAfter, block.timestamp)
        );
        fundIsolation.executeCrossPoolTransfer(proposalId);

        // Step 4: Warp past timelock
        vm.warp(transfer.executeAfter + 1);

        // Step 5: Execute transfer (M8 fix: onlyMultisig)
        vm.prank(multisig);
        fundIsolation.executeCrossPoolTransfer(proposalId);

        // Step 6: Verify pool balances updated
        assertEq(
            fundIsolation.getPoolBalance(PROMOTION_POOL_ID),
            promotionBefore - transferAmount,
            "Promotion pool decreased"
        );
        assertEq(
            fundIsolation.getPoolBalance(MARKETING_POOL_ID),
            marketingBefore + transferAmount,
            "Marketing pool increased"
        );

        // Verify transfer status
        IFundIsolation.CrossPoolTransfer memory executedTransfer = fundIsolation.getTransfer(proposalId);
        assertEq(
            uint8(executedTransfer.status),
            uint8(IFundIsolation.TransferStatus.Executed),
            "Transfer should be Executed"
        );
    }

    // ====================================================================
    // Test 6: Treasury Spending Full Flow
    // ====================================================================

    /// @notice Treasury spending: propose -> sign -> timelock -> execute -> verify FundIsolation withdrawal
    function test_treasurySpendingFullFlow() public {
        address recipient = makeAddr("spendingRecipient");
        uint256 spendAmount = 1_000_000 * 1e18; // 1M OPC

        uint256 treasuryPoolBefore = fundIsolation.getPoolBalance(TREASURY_POOL_ID);

        // Step 1: Signer1 proposes spending
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(recipient, spendAmount, "Integration test spending");
        assertEq(proposalId, 0, "First proposal should have ID 0");

        // Step 2: Signer2 signs the proposal
        vm.prank(signer2);
        treasury.signProposal(proposalId);

        // Verify proposal has 2 signatures
        ITreasury.SpendingProposal memory proposal = treasury.getProposal(proposalId);
        assertEq(proposal.signatures.length, 2, "Should have 2 signatures");

        // Step 3: Cannot execute before timelock
        vm.expectRevert(abi.encodeWithSelector(ITreasury.ProposalNotReady.selector, proposal.executeAfter));
        treasury.executeSpending(proposalId);

        // Step 4: Warp past timelock
        vm.warp(proposal.executeAfter + 1);

        // Step 5: Execute spending — Treasury calls FundIsolation.withdraw on behalf
        // Treasury must be the pool manager for TREASURY_POOL_ID
        treasury.executeSpending(proposalId);

        // Step 6: Verify recipient received tokens
        assertEq(opcToken.balanceOf(recipient), spendAmount, "Recipient should receive 1M OPC");

        // Step 7: Verify currentYearSpent increased
        assertEq(treasury.currentYearSpent(), spendAmount, "currentYearSpent should equal spendAmount");

        // Step 8: Verify FundIsolation pool balance decreased
        assertEq(
            fundIsolation.getPoolBalance(TREASURY_POOL_ID),
            treasuryPoolBefore - spendAmount,
            "Treasury pool balance decreased by spend amount"
        );
    }

    // ====================================================================
    // Test 7: Burn Tier Transitions
    // ====================================================================

    /// @notice Verify burn rate transitions through all 5 tiers as circulating supply decreases
    function test_burnTierTransitions() public {
        // Cache pool balances before pranking
        uint256 reserveBalance = fundIsolation.getPoolBalance(RESERVE_POOL_ID);
        uint256 promotionBalance = fundIsolation.getPoolBalance(PROMOTION_POOL_ID);
        uint256 marketingBalance = fundIsolation.getPoolBalance(MARKETING_POOL_ID);
        uint256 liquidityBalance = fundIsolation.getPoolBalance(LIQUIDITY_POOL_ID);
        uint256 treasuryBalance = fundIsolation.getPoolBalance(TREASURY_POOL_ID);
        uint256 airdropBalance = fundIsolation.getPoolBalance(AIRDROP_POOL_ID);

        // Give alice tokens from all available pools so she has enough to burn through all tiers.
        // Total from pools: 200+50+50+15+300+150 = 765M
        // Also FounderVesting(100M) + LiquidityVesting(135M) = 235M locked, total circ = 1B
        // Alice needs to burn ~800M to reach Tier 4 (circ < 200M).
        // She has 765M which is enough.

        vm.prank(multisig);
        fundIsolation.withdraw(RESERVE_POOL_ID, alice, reserveBalance);

        vm.prank(multisig);
        fundIsolation.withdraw(PROMOTION_POOL_ID, alice, promotionBalance);

        vm.prank(multisig);
        fundIsolation.withdraw(MARKETING_POOL_ID, alice, marketingBalance);

        vm.prank(multisig);
        fundIsolation.withdraw(LIQUIDITY_POOL_ID, alice, liquidityBalance);

        // Treasury pool manager is now PERMANENTLY hard-coupled to Treasury
        // (red-team H8 / S3-F8 fix — updatePoolManager reverts for TREASURY_POOL_ID).
        // Treasury's spending flow is capped at 5% annual budget (15M OPC)
        // which is FAR less than the 300M pool balance — not enough to push
        // circulating supply through all 5 burn tiers.
        //
        // Workaround: use vm.deal-equivalent forge-std `deal` to credit
        // alice with the equivalent treasuryBalance directly, adjusting
        // totalSupply so the circulating-supply math remains coherent.
        // This skips both the FundIsolation withdraw and the Treasury
        // spending flow. It's a test-only shortcut — production code is
        // unaffected.
        deal(address(opcToken), alice, opcToken.balanceOf(alice) + treasuryBalance, true);

        // Airdrop pool manager is AirdropVesting; update it to multisig for this test
        vm.prank(governance);
        fundIsolation.updatePoolManager(AIRDROP_POOL_ID, multisig);
        vm.prank(multisig);
        fundIsolation.withdraw(AIRDROP_POOL_ID, alice, airdropBalance);

        // Tier 0: circ > 900M -> rate = 1000 (10%)
        assertEq(burnManager.getCurrentBurnRate(), Constants.BURN_RATE_TIER_0, "Tier 0 = 10%");
        assertGt(opcToken.circulatingSupply(), Constants.BURN_TIER_0_THRESHOLD, "Circ > 900M for Tier 0");

        // Burn until circ drops below 900M -> Tier 1
        _burnAliceDirectUntilCircBelow(Constants.BURN_TIER_0_THRESHOLD);
        assertEq(burnManager.getCurrentBurnRate(), Constants.BURN_RATE_TIER_1, "Tier 1 = 5%");

        // Burn until circ drops below 700M -> Tier 2
        _burnAliceDirectUntilCircBelow(Constants.BURN_TIER_1_THRESHOLD);
        assertEq(burnManager.getCurrentBurnRate(), Constants.BURN_RATE_TIER_2, "Tier 2 = 2%");

        // Burn until circ drops below 500M -> Tier 3
        _burnAliceDirectUntilCircBelow(Constants.BURN_TIER_2_THRESHOLD);
        assertEq(burnManager.getCurrentBurnRate(), Constants.BURN_RATE_TIER_3, "Tier 3 = 1%");

        // Burn alice's remaining tokens toward 200M
        _burnAliceDirectUntilCircBelow(Constants.BURN_TIER_3_THRESHOLD);

        // Alice has burned all she can. Remaining circ ~235M is in FounderVesting(100M)
        // and LiquidityVesting(135M). Release LiquidityVesting tokens to multisig and burn them.
        vm.warp(liquidityVesting.vestingEnd() + 1);
        liquidityVesting.release();
        uint256 multisigBalance = opcToken.balanceOf(multisig);
        assertTrue(multisigBalance > 0, "Multisig should have LiquidityVesting tokens");
        vm.prank(multisig);
        opcToken.burn(multisigBalance);

        // Also release FounderVesting tokens and burn to reach Tier 4
        vm.warp(founderVesting.vestingEnd() + 1);
        vm.prank(founderColdWallet);
        founderVesting.release();
        uint256 coldBalance = opcToken.balanceOf(founderColdWallet);
        vm.prank(founderColdWallet);
        opcToken.burn(coldBalance);

        // Now circ should be below 200M
        assertLt(opcToken.circulatingSupply(), Constants.BURN_TIER_3_THRESHOLD, "Circ < 200M for Tier 4");
        assertEq(burnManager.getCurrentBurnRate(), Constants.BURN_RATE_TIER_4, "Tier 4 = 0.1%");
    }

    /// @dev Burns tokens from alice directly (using OPCToken.burn) until circulating supply drops below target.
    function _burnAliceDirectUntilCircBelow(uint256 targetThreshold) internal {
        uint256 circ = opcToken.circulatingSupply();
        if (circ <= targetThreshold) return;

        uint256 burnNeeded = circ - targetThreshold;
        uint256 aliceBalance = opcToken.balanceOf(alice);

        // Only burn up to alice's balance
        uint256 toBurn = burnNeeded > aliceBalance ? aliceBalance : burnNeeded;
        vm.prank(alice);
        opcToken.burn(toBurn);
    }
}
