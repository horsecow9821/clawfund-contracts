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
import {Governance} from "../../src/governance/Governance.sol";
import {IdentityGateway} from "../../src/governance/IdentityGateway.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {IAirdropVesting} from "../../src/interfaces/IAirdropVesting.sol";
import {IBurnManager} from "../../src/interfaces/IBurnManager.sol";
import {IOPCToken} from "../../src/interfaces/IOPCToken.sol";
import {IFundIsolation} from "../../src/interfaces/IFundIsolation.sol";
import {IGovernance} from "../../src/interfaces/IGovernance.sol";

/// @title M2Integration - Integration tests for M2 (Governance, IdentityGateway) x M1 cross-contract flows
/// @notice Validates the full M1+M2 deployment, voting round lifecycle, proposal execution on
///         BurnManager/FundIsolation, IdentityGateway registration, and emergency pause/recovery.
contract M2Integration is Test {
    // ============ M1 Contracts ============
    OPCToken public opcToken;
    ManualPriceOracle public priceOracle;
    FounderVesting public founderVesting;
    FounderFee public founderFee;
    BurnManager public burnManager;
    FundIsolation public fundIsolation;
    Treasury public treasury;
    AirdropVesting public airdropVesting;
    LiquidityVesting public liquidityVesting;

    // ============ M2 Contracts ============
    Governance public governance;
    IdentityGateway public gateway;

    // ============ Actors ============
    address public deployer;
    address public founderColdWallet;
    address public founderHotWallet;
    address public multisig;
    address public maintainerMultisig;
    address public signer1;
    address public signer2;
    address public trustedForwarder;
    address public verifier;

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

    // Agent addresses — generated in setUp
    address[] public agents;
    uint256 public constant NUM_AGENTS = 50;

    function setUp() public {
        deployer = address(this);
        founderColdWallet = makeAddr("founderColdWallet");
        founderHotWallet = makeAddr("founderHotWallet");
        multisig = makeAddr("multisig");
        maintainerMultisig = makeAddr("maintainerMultisig");
        signer1 = makeAddr("signer1");
        signer2 = makeAddr("signer2");
        trustedForwarder = makeAddr("trustedForwarder");
        verifier = makeAddr("verifier");

        // =====================================================
        // STEP 1: Deploy all M1 contracts (same as M1Integration)
        // =====================================================

        // 1. OPCToken
        opcToken = new OPCToken();

        // 2. ManualPriceOracle
        priceOracle = new ManualPriceOracle(multisig, Constants.INITIAL_OPC_PRICE, 86_400);

        // 3. FounderVesting
        founderVesting = new FounderVesting(address(opcToken), founderColdWallet, 365 days, 365 days);

        // 4. FounderFee
        founderFee = new FounderFee(address(opcToken), founderHotWallet);

        // 5. BurnManager (UUPS proxy)
        {
            BurnManager burnImpl = new BurnManager();
            bytes memory initData = abi.encodeCall(BurnManager.initialize, (address(opcToken)));
            ERC1967Proxy proxy = new ERC1967Proxy(address(burnImpl), initData);
            burnManager = BurnManager(address(proxy));
        }

        // 6. FundIsolation (UUPS proxy)
        {
            FundIsolation fiImpl = new FundIsolation();
            bytes memory initData = abi.encodeCall(FundIsolation.initialize, (address(opcToken), multisig, 48 hours));
            ERC1967Proxy proxy = new ERC1967Proxy(address(fiImpl), initData);
            fundIsolation = FundIsolation(address(proxy));
        }

        // 7. Treasury (UUPS proxy)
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

        // 8. AirdropVesting (UUPS proxy)
        {
            AirdropVesting avImpl = new AirdropVesting();
            bytes memory initData = abi.encodeCall(AirdropVesting.initialize, (address(opcToken), multisig));
            ERC1967Proxy proxy = new ERC1967Proxy(address(avImpl), initData);
            airdropVesting = AirdropVesting(address(proxy));
        }

        // 9. LiquidityVesting
        liquidityVesting = new LiquidityVesting(address(opcToken), multisig, 180 days, 365 days);

        // =====================================================
        // STEP 2: M1 configuration
        // =====================================================

        opcToken.setBurnManager(address(burnManager));
        opcToken.setAirdropVesting(address(airdropVesting));
        airdropVesting.setFundIsolation(address(fundIsolation));

        // 12. Distribute 1B OPC
        address[] memory recipients = new address[](3);
        uint256[] memory amounts = new uint256[](3);
        recipients[0] = address(founderVesting);
        amounts[0] = Constants.FOUNDER_ALLOCATION;
        recipients[1] = deployer;
        amounts[1] = DEPLOYER_POOL_AMOUNT;
        recipients[2] = address(liquidityVesting);
        amounts[2] = Constants.LIQUIDITY_VESTING_ALLOCATION;
        opcToken.distributeTo(recipients, amounts);

        // 13. Register pools and deposit
        opcToken.approve(address(fundIsolation), DEPLOYER_POOL_AMOUNT);
        _registerPoolAndDeposit("M1_Treasury", address(treasury), Constants.TREASURY_ALLOCATION);
        _registerPoolAndDeposit("Growth_Airdrop", address(airdropVesting), Constants.AIRDROP_ALLOCATION);
        _registerPoolAndDeposit("Growth_Promotion", multisig, Constants.PROMOTION_ALLOCATION);
        _registerPoolAndDeposit("Growth_Marketing", multisig, Constants.MARKETING_ALLOCATION);
        _registerPoolAndDeposit("Liquidity_Pool", multisig, Constants.LIQUIDITY_SEED_ALLOCATION);
        _registerPoolAndDeposit("Reserve_Pool", multisig, Constants.RESERVE_ALLOCATION);

        // =====================================================
        // STEP 3: Deploy M2 contracts
        // =====================================================

        // Deploy Governance (UUPS proxy) (no trustedForwarder after C7 fix;
        // H15: real burnManager + treasury from M1 are added to whitelist)
        {
            Governance govImpl = new Governance();
            bytes memory initData = abi.encodeCall(
                Governance.initialize,
                (
                    deployer,
                    address(airdropVesting),
                    address(fundIsolation),
                    maintainerMultisig,
                    address(burnManager),
                    address(treasury)
                )
            );
            ERC1967Proxy proxy = new ERC1967Proxy(address(govImpl), initData);
            governance = Governance(address(proxy));
        }

        // Deploy IdentityGateway
        gateway = new IdentityGateway(address(governance), verifier, multisig);

        // =====================================================
        // STEP 4: M1 <-> M2 linkage
        // =====================================================

        governance.initIdentityGateway(address(gateway));
        airdropVesting.initVoteOracle(address(governance));
        burnManager.setGovernance(address(governance));
        fundIsolation.setGovernance(address(governance));

        // NOTE: BurnManager + Treasury are already whitelisted as proposal targets
        // by Governance.initialize() per red-team H15 / S5-F7 fix — no explicit
        // addProposalTarget call is required here (doing so would revert with
        // TargetAlreadyWhitelisted).

        // =====================================================
        // STEP 5: Create 50 agent addresses
        // =====================================================

        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            agents.push(makeAddr(string.concat("agent", vm.toString(i))));
        }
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

    /// @dev Register all 50 agents via IdentityGateway, warp past cooldown, enable voting
    function _registerAndEnableAllAgents() internal {
        // Register all agents via gateway (verifier calls)
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            vm.prank(verifier);
            gateway.registerAgentOn(agents[i]);
        }

        // Warp past registration cooldown (7 days)
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN + 1);

        // Each agent enables voting
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            vm.prank(agents[i]);
            governance.enableVoting();
        }
    }

    /// @dev Screening commit+reveal for 50 agents across 3 assets (30/15/5 split)
    function _doScreeningPhase(
        bytes32 roundId,
        string[3] memory assetNames
    ) internal {
        // Commit phase
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            bytes32 salt = keccak256(abi.encodePacked("screening_salt", i));
            string memory asset;
            if (i < 30) asset = assetNames[0];
            else if (i < 45) asset = assetNames[1];
            else asset = assetNames[2];

            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(abi.encodePacked(agents[i], asset, salt));
            vm.prank(agents[i]);
            governance.commitScreening(roundId, commitHash);
        }
    }

    /// @dev Screening reveal for 50 agents (must be called during reveal window)
    function _doScreeningReveal(
        bytes32 roundId,
        string[3] memory assetNames
    ) internal {
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            bytes32 salt = keccak256(abi.encodePacked("screening_salt", i));
            string memory asset;
            if (i < 30) asset = assetNames[0];
            else if (i < 45) asset = assetNames[1];
            else asset = assetNames[2];

            vm.prank(agents[i]);
            governance.revealScreening(roundId, asset, salt);
        }
    }

    /// @dev Action commit for 50 agents on a single asset (must be called during action commit window)
    function _doActionCommit(bytes32 roundId, string memory asset) internal {
        bytes32 assetHash = keccak256(bytes(asset));
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            bytes32 salt = keccak256(abi.encodePacked("action_salt", i));
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(
                abi.encodePacked(agents[i], asset, IGovernance.ActionChoice.Buy, uint256(5000), salt)
            );
            vm.prank(agents[i]);
            governance.commitAction(roundId, assetHash, commitHash);
        }
    }

    /// @dev Action reveal for 50 agents on a single asset (must be called during action reveal window)
    function _doActionReveal(bytes32 roundId, string memory asset) internal {
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            bytes32 salt = keccak256(abi.encodePacked("action_salt", i));
            vm.prank(agents[i]);
            governance.revealAction(roundId, asset, IGovernance.ActionChoice.Buy, 5000, salt);
        }
    }

    /// @dev Run a full voting round: create, screening commit+reveal, tally, action commit+reveal, finalize
    /// @param roundId Unique round ID
    /// @param assetNames 3 asset names for screening (agents split across them)
    /// @return topAssetName The top-voted asset name (for action round reference)
    function _runFullVotingRound(
        bytes32 roundId,
        string[3] memory assetNames
    ) internal returns (string memory topAssetName) {
        uint256 now_ = block.timestamp;

        governance.createRound(roundId, "crypto", now_, 1 hours, 1 hours, 1 hours);

        _doScreeningPhase(roundId, assetNames);

        vm.warp(now_ + 1 hours);
        _doScreeningReveal(roundId, assetNames);

        vm.warp(now_ + 2 hours);
        governance.tallyScreening(roundId);

        topAssetName = assetNames[0];
        _doActionCommit(roundId, topAssetName);

        vm.warp(now_ + 3 hours);
        _doActionReveal(roundId, topAssetName);

        vm.warp(now_ + 4 hours);
        governance.finalizeRound(roundId);
    }

    /// @dev Run a full proposal voting flow: 50 agents commit+reveal (majority yes), finalize
    /// @param proposalId The proposal ID to vote on
    function _voteAndFinalizeProposal(uint256 proposalId) internal {
        IGovernance.Proposal memory p = governance.getProposal(proposalId);

        // If proposal is in Discussion, warp to commitStart
        if (p.status == IGovernance.ProposalStatus.Discussion) {
            vm.warp(p.commitStart);
        }

        // Commit phase: all 50 agents vote yes
        bytes32[] memory salts = new bytes32[](NUM_AGENTS);
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            salts[i] = keccak256(abi.encodePacked("proposal_salt", proposalId, i));
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(abi.encodePacked(agents[i], true, salts[i]));
            vm.prank(agents[i]);
            governance.commitProposalVote(proposalId, commitHash);
        }

        // Warp to reveal phase
        vm.warp(p.commitEnd);

        // Reveal phase: all vote yes
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            vm.prank(agents[i]);
            governance.revealProposalVote(proposalId, true, salts[i]);
        }

        // Warp past reveal end
        vm.warp(p.revealEnd);

        // Finalize
        governance.finalizeProposal(proposalId);
    }

    // ====================================================================
    // Test 1: Full Voting Round Lifecycle
    // ====================================================================

    /// @notice End-to-end voting round with 50 agents, plus AirdropVesting integration
    function test_fullVotingRoundLifecycle() public {
        _registerAndEnableAllAgents();

        bytes32 roundId = keccak256("2026-03-21_crypto_daily");
        string[3] memory assets = [string("BTC/USDT"), "ETH/USDT", "SOL/USDT"];

        string memory topAsset = _runFullVotingRound(roundId, assets);

        // Verify round finalized
        IGovernance.VotingRound memory round = governance.getRound(roundId);
        assertEq(uint8(round.status), uint8(IGovernance.RoundStatus.Finalized), "Round should be Finalized");
        assertEq(round.participantCount, NUM_AGENTS, "All 50 agents should have participated");

        // Verify screening results contain the top asset
        (string[] memory topAssets,) = governance.getScreeningResults(roundId);
        bool found = false;
        for (uint256 i = 0; i < topAssets.length; i++) {
            if (keccak256(bytes(topAssets[i])) == keccak256(bytes(topAsset))) {
                found = true;
                break;
            }
        }
        assertTrue(found, "Top asset should be in screening results");

        // --- AirdropVesting integration ---
        // Agent 0 claims an airdrop first (needed for recordVote to work)
        address agent0 = agents[0];
        _claimAs(agent0, 0); // Tier 0

        // Verify agent0 has airdrop allocation
        IAirdropVesting.AirdropAllocation memory allocBefore = airdropVesting.getAllocation(agent0);
        assertEq(allocBefore.totalAmount, Constants.AIRDROP_TIER_0_AMOUNT, "Agent0 should have Tier 0 allocation");
        uint256 voteCountBefore = allocBefore.voteCount;

        // Agent 0 claims vote credit
        vm.prank(agent0);
        governance.claimVoteCredit(roundId);

        // Verify voteCount incremented in AirdropVesting
        IAirdropVesting.AirdropAllocation memory allocAfter = airdropVesting.getAllocation(agent0);
        assertEq(allocAfter.voteCount, voteCountBefore + 1, "VoteCount should increment by 1 after claimVoteCredit");

        // Verify agent totalVotes in Governance also incremented
        IGovernance.AgentInfo memory agentInfo = governance.getAgentInfo(agent0);
        assertEq(agentInfo.totalVotes, 1, "Agent totalVotes in Governance should be 1");

        // Verify a non-airdrop agent can also claim credit (no revert, just no recordVote effect)
        address agent1 = agents[1];
        vm.prank(agent1);
        governance.claimVoteCredit(roundId);

        IGovernance.AgentInfo memory agentInfo1 = governance.getAgentInfo(agent1);
        assertEq(agentInfo1.totalVotes, 1, "Non-airdrop agent totalVotes should also be 1");
    }

    // ====================================================================
    // Test 2: Proposal Executes BurnManager updateThresholds
    // ====================================================================

    /// @notice Governance proposal changes BurnManager thresholds via on-chain execution
    function test_proposalExecutesBurnManagerUpdate() public {
        _registerAndEnableAllAgents();

        // Prepare new thresholds and rates for BurnManager
        uint256[5] memory newThresholds = [
            uint256(800_000_000 * 1e18),
            600_000_000 * 1e18,
            400_000_000 * 1e18,
            150_000_000 * 1e18,
            0
        ];
        uint256[5] memory newRates = [
            uint256(800),  // 8%
            400,           // 4%
            150,           // 1.5%
            80,            // 0.8%
            10             // 0.1%
        ];

        // Encode calldata for BurnManager.updateThresholds
        bytes memory callData = abi.encodeCall(BurnManager.updateThresholds, (newThresholds, newRates));

        // Create ParameterChange proposal targeting BurnManager
        vm.prank(agents[0]);
        uint256 proposalId = governance.createProposal(
            IGovernance.ProposalType.ParameterChange,
            "Update burn thresholds",
            address(burnManager),
            callData
        );

        // Vote and finalize (all 50 agents vote yes)
        _voteAndFinalizeProposal(proposalId);

        // Verify proposal passed
        IGovernance.Proposal memory p = governance.getProposal(proposalId);
        assertEq(uint8(p.status), uint8(IGovernance.ProposalStatus.Passed), "Proposal should be Passed");

        // Record old tiers
        IBurnManager.BurnTier[5] memory oldTiers = burnManager.getTiers();
        assertEq(oldTiers[0].threshold, Constants.BURN_TIER_0_THRESHOLD, "Old tier 0 should be 900M");

        // Warp past timelock (ParameterChange = 24 hours)
        vm.warp(p.executeAfter);

        // Execute proposal
        governance.executeProposal(proposalId);

        // Verify BurnManager thresholds actually changed
        IBurnManager.BurnTier[5] memory updatedTiers = burnManager.getTiers();
        assertEq(updatedTiers[0].threshold, 800_000_000 * 1e18, "Tier 0 threshold should be 800M");
        assertEq(updatedTiers[0].rate, 800, "Tier 0 rate should be 8%");
        assertEq(updatedTiers[1].threshold, 600_000_000 * 1e18, "Tier 1 threshold should be 600M");
        assertEq(updatedTiers[1].rate, 400, "Tier 1 rate should be 4%");
        assertEq(updatedTiers[2].threshold, 400_000_000 * 1e18, "Tier 2 threshold should be 400M");
        assertEq(updatedTiers[2].rate, 150, "Tier 2 rate should be 1.5%");
        assertEq(updatedTiers[3].threshold, 150_000_000 * 1e18, "Tier 3 threshold should be 150M");
        assertEq(updatedTiers[3].rate, 80, "Tier 3 rate should be 0.8%");
        assertEq(updatedTiers[4].threshold, 0, "Tier 4 threshold should be 0");
        assertEq(updatedTiers[4].rate, 10, "Tier 4 rate should be 0.1%");

        // Verify proposal marked as Executed
        IGovernance.Proposal memory pFinal = governance.getProposal(proposalId);
        assertEq(uint8(pFinal.status), uint8(IGovernance.ProposalStatus.Executed), "Proposal should be Executed");
    }

    // ====================================================================
    // Test 3: Proposal Executes CrossPoolTransfer via FundIsolation
    // ====================================================================

    /// @notice Governance proposal marks a cross-pool transfer's community vote as passed
    function test_proposalExecutesCrossPoolTransfer() public {
        _registerAndEnableAllAgents();

        // Step 1: Multisig proposes a cross-pool transfer on FundIsolation
        uint256 transferAmount = 5_000_000 * 1e18; // 5M OPC
        vm.prank(multisig);
        uint256 fiProposalId =
            fundIsolation.proposeCrossPoolTransfer(PROMOTION_POOL_ID, MARKETING_POOL_ID, transferAmount);

        // Verify transfer is pending and community vote not passed
        IFundIsolation.CrossPoolTransfer memory transfer = fundIsolation.getTransfer(fiProposalId);
        assertFalse(transfer.communityVotePassed, "Community vote should not be passed yet");

        // Step 2: Create governance proposal to call markCommunityVotePassed
        bytes memory callData = abi.encodeCall(FundIsolation.markCommunityVotePassed, (fiProposalId));

        vm.prank(agents[0]);
        uint256 govProposalId = governance.createProposal(
            IGovernance.ProposalType.CrossPoolTransfer,
            "Approve cross-pool transfer Promotion->Marketing",
            address(fundIsolation),
            callData
        );

        // Step 3: Vote and finalize proposal
        _voteAndFinalizeProposal(govProposalId);

        IGovernance.Proposal memory p = governance.getProposal(govProposalId);
        assertEq(uint8(p.status), uint8(IGovernance.ProposalStatus.Passed), "Proposal should be Passed");

        // Step 4: Warp past governance timelock (CrossPoolTransfer = 48 hours)
        vm.warp(p.executeAfter);

        // Step 5: Execute governance proposal -> calls FundIsolation.markCommunityVotePassed
        governance.executeProposal(govProposalId);

        // Step 6: Verify transfer's communityVotePassed = true
        IFundIsolation.CrossPoolTransfer memory updatedTransfer = fundIsolation.getTransfer(fiProposalId);
        assertTrue(updatedTransfer.communityVotePassed, "Community vote should now be passed");

        // Step 7: Warp past FundIsolation timelock and execute the actual transfer
        vm.warp(updatedTransfer.executeAfter);

        uint256 promoBefore = fundIsolation.getPoolBalance(PROMOTION_POOL_ID);
        uint256 marketBefore = fundIsolation.getPoolBalance(MARKETING_POOL_ID);

        vm.prank(multisig);
        fundIsolation.executeCrossPoolTransfer(fiProposalId);

        assertEq(
            fundIsolation.getPoolBalance(PROMOTION_POOL_ID),
            promoBefore - transferAmount,
            "Promotion pool should decrease"
        );
        assertEq(
            fundIsolation.getPoolBalance(MARKETING_POOL_ID),
            marketBefore + transferAmount,
            "Marketing pool should increase"
        );
    }

    // ====================================================================
    // Test 4: IdentityGateway Registration Flow
    // ====================================================================

    /// @notice IdentityGateway verifier registers agents individually and in batch
    function test_identityGatewayRegistrationFlow() public {
        address gwVerifier = address(0xBEEF);
        address gwOwner = makeAddr("gwOwner");

        // Deploy a fresh gateway with verifier = 0xBEEF
        IdentityGateway gw = new IdentityGateway(address(governance), gwVerifier, gwOwner);

        // Rotate gateway via admin timelock (R2 RC2 pattern)
        bytes4 sel = bytes4(0x0ef1adcd);
        governance.scheduleAdminChange(sel, address(gw));
        vm.warp(block.timestamp + 48 hours);
        governance.executeAdminChange(sel, address(gw));

        address agent1 = makeAddr("gw_agent1");
        address agent2 = makeAddr("gw_agent2");
        address agent3 = makeAddr("gw_agent3");

        // Verifier registers agent1 individually
        vm.prank(gwVerifier);
        gw.registerAgentOn(agent1);

        // Verify agent1 is registered in Governance
        assertTrue(governance.isRegistered(agent1), "Agent1 should be registered");

        // Verifier registers agent2 and agent3 in batch
        address[] memory batchAgents = new address[](2);
        batchAgents[0] = agent2;
        batchAgents[1] = agent3;

        vm.prank(gwVerifier);
        gw.registerAgentBatch(batchAgents);

        // Verify all 3 are registered
        assertTrue(governance.isRegistered(agent2), "Agent2 should be registered");
        assertTrue(governance.isRegistered(agent3), "Agent3 should be registered");

        // Verify totalRegisteredAgents = 3
        assertEq(governance.totalRegisteredAgents(), 3, "Total registered should be 3");

        // Verify all agents can enable voting after cooldown
        vm.warp(block.timestamp + Constants.REGISTRATION_COOLDOWN + 1);

        vm.prank(agent1);
        governance.enableVoting();
        assertTrue(governance.isVotingEnabled(agent1), "Agent1 should have voting enabled");

        vm.prank(agent2);
        governance.enableVoting();
        assertTrue(governance.isVotingEnabled(agent2), "Agent2 should have voting enabled");

        vm.prank(agent3);
        governance.enableVoting();
        assertTrue(governance.isVotingEnabled(agent3), "Agent3 should have voting enabled");

        assertEq(governance.totalVotingAgents(), 3, "Total voting agents should be 3");
    }

    // ====================================================================
    // Test 5: FundIsolation V2 Governance Role
    // ====================================================================

    /// @notice Verify governance role access control on FundIsolation.markCommunityVotePassed
    function test_fundIsolationV2GovernanceRole() public {
        // First create a cross-pool transfer proposal
        vm.prank(multisig);
        uint256 proposalId =
            fundIsolation.proposeCrossPoolTransfer(PROMOTION_POOL_ID, MARKETING_POOL_ID, 1_000_000 * 1e18);

        // Verify governance can call markCommunityVotePassed
        vm.prank(address(governance));
        fundIsolation.markCommunityVotePassed(proposalId);

        IFundIsolation.CrossPoolTransfer memory transfer = fundIsolation.getTransfer(proposalId);
        assertTrue(transfer.communityVotePassed, "Governance should be able to mark vote passed");

        // Create another transfer for further tests
        vm.prank(multisig);
        uint256 proposalId2 =
            fundIsolation.proposeCrossPoolTransfer(PROMOTION_POOL_ID, MARKETING_POOL_ID, 500_000 * 1e18);

        // Red-team S3-F2 (C4) fix: owner can NOT mark community vote anymore.
        // Only the Governance contract can. This test was previously named
        // "owner should also be able" and was the exact C4 bug under test.
        vm.expectRevert(IFundIsolation.NotAuthorized.selector);
        fundIsolation.markCommunityVotePassed(proposalId2);

        // Create a third transfer to test unauthorized access
        vm.prank(multisig);
        uint256 proposalId3 =
            fundIsolation.proposeCrossPoolTransfer(PROMOTION_POOL_ID, MARKETING_POOL_ID, 200_000 * 1e18);

        // Verify random address cannot call markCommunityVotePassed
        address random = makeAddr("random");
        vm.prank(random);
        vm.expectRevert(IFundIsolation.NotAuthorized.selector);
        fundIsolation.markCommunityVotePassed(proposalId3);

        // Verify multisig cannot call markCommunityVotePassed (only governance, post-C4).
        vm.prank(multisig);
        vm.expectRevert(IFundIsolation.NotAuthorized.selector);
        fundIsolation.markCommunityVotePassed(proposalId3);

        // Verify multisig can still propose cross-pool transfers
        vm.prank(multisig);
        uint256 proposalId4 =
            fundIsolation.proposeCrossPoolTransfer(RESERVE_POOL_ID, MARKETING_POOL_ID, 100_000 * 1e18);
        assertEq(proposalId4, 3, "Should be the 4th proposal (id=3)");
    }

    // ====================================================================
    // Test 6: Emergency Pause and Recovery
    // ====================================================================

    /// @dev Helper: commit screening for a range of agents
    function _commitScreeningRange(
        bytes32 roundId,
        string memory asset,
        bytes32[] memory salts,
        uint256 startIdx,
        uint256 endIdx
    ) internal {
        for (uint256 i = startIdx; i < endIdx; i++) {
            salts[i] = keccak256(abi.encodePacked("pause_salt", i));
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(abi.encodePacked(agents[i], asset, salts[i]));
            vm.prank(agents[i]);
            governance.commitScreening(roundId, commitHash);
        }
    }

    /// @dev Helper: all agents reveal screening
    function _revealScreeningAll(
        bytes32 roundId,
        string memory asset,
        bytes32[] memory salts
    ) internal {
        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            vm.prank(agents[i]);
            governance.revealScreening(roundId, asset, salts[i]);
        }
    }

    /// @dev Helper: all agents commit+reveal action for a single asset, then finalize
    function _completeActionPhase(
        bytes32 roundId,
        string memory asset,
        uint256 actionEnd,
        uint256 actionRevealEnd
    ) internal {
        bytes32 assetHash = keccak256(bytes(asset));
        bytes32[] memory actionSalts = new bytes32[](NUM_AGENTS);

        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            actionSalts[i] = keccak256(abi.encodePacked("pause_action_salt", i));
            // H9 fix: commit hash includes voter address
            bytes32 commitHash = keccak256(
                abi.encodePacked(agents[i], asset, IGovernance.ActionChoice.Buy, uint256(5000), actionSalts[i])
            );
            vm.prank(agents[i]);
            governance.commitAction(roundId, assetHash, commitHash);
        }

        vm.warp(actionEnd);

        for (uint256 i = 0; i < NUM_AGENTS; i++) {
            vm.prank(agents[i]);
            governance.revealAction(roundId, asset, IGovernance.ActionChoice.Buy, 5000, actionSalts[i]);
        }

        vm.warp(actionRevealEnd);

        governance.finalizeRound(roundId);
    }

    /// @notice Pause during voting round, verify commits revert, unpause extends deadlines, complete round
    function test_emergencyPauseAndRecovery() public {
        _registerAndEnableAllAgents();

        bytes32 roundId = keccak256("2026-03-21_pause_test");
        string memory asset1 = "BTC/USDT";
        bytes32[] memory salts = new bytes32[](NUM_AGENTS);
        uint256 screeningEndBefore;

        // Create round and commit first 25 agents
        {
            uint256 now_ = block.timestamp;
            governance.createRound(roundId, "crypto", now_, 4 hours, 2 hours, 4 hours);
            _commitScreeningRange(roundId, asset1, salts, 0, 25);
            screeningEndBefore = governance.getRound(roundId).screeningEnd;
        }

        // Emergency pause
        uint256 pauseTime = block.timestamp;
        vm.prank(maintainerMultisig);
        governance.emergencyPause();

        // Verify: commitScreening reverts during pause
        {
            bytes32 testSalt = keccak256(abi.encodePacked("pause_salt", uint256(25)));
            // H9 fix: commit hash includes voter address
            bytes32 testCommit = keccak256(abi.encodePacked(agents[25], asset1, testSalt));
            vm.prank(agents[25]);
            vm.expectRevert(); // EnforcedPause
            governance.commitScreening(roundId, testCommit);
        }

        // Warp 2 hours while paused, then unpause
        uint256 pauseDuration = 2 hours;
        vm.warp(pauseTime + pauseDuration);
        governance.unpause();

        // Verify deadlines extended
        IGovernance.VotingRound memory roundAfter = governance.getRound(roundId);
        assertEq(
            roundAfter.screeningEnd,
            screeningEndBefore + pauseDuration,
            "Screening end should be extended by pause duration"
        );
        assertEq(roundAfter.pausedDuration, pauseDuration, "Paused duration should be recorded");

        // Complete the round after unpause
        _commitScreeningRange(roundId, asset1, salts, 25, NUM_AGENTS);

        vm.warp(roundAfter.screeningEnd);
        _revealScreeningAll(roundId, asset1, salts);

        vm.warp(roundAfter.screeningRevealEnd);
        governance.tallyScreening(roundId);

        _completeActionPhase(roundId, asset1, roundAfter.actionEnd, roundAfter.actionRevealEnd);

        // Verify round finalized successfully
        IGovernance.VotingRound memory finalRound = governance.getRound(roundId);
        assertEq(uint8(finalRound.status), uint8(IGovernance.RoundStatus.Finalized), "Round should be Finalized");
        assertEq(finalRound.participantCount, NUM_AGENTS, "All 50 agents should have participated");
    }
}
