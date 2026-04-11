// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {Treasury} from "../../src/treasury/Treasury.sol";
import {ITreasury} from "../../src/interfaces/ITreasury.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract TreasuryTest is Test {
    OPCToken public token;
    FundIsolation public fundIsolation;
    Treasury public treasury;
    address public signer1;
    address public signer2;
    address public signer3;
    address public alice;

    bytes32 constant TREASURY_POOL_ID = keccak256("M1_Treasury");

    function setUp() public {
        signer1 = makeAddr("signer1");
        signer2 = makeAddr("signer2");
        signer3 = makeAddr("signer3");
        alice = makeAddr("alice");

        token = new OPCToken();

        // Deploy FundIsolation via UUPS proxy
        FundIsolation fiImpl = new FundIsolation();
        ERC1967Proxy fiProxy = new ERC1967Proxy(
            address(fiImpl), abi.encodeCall(FundIsolation.initialize, (address(token), address(this), 48 hours))
        );
        fundIsolation = FundIsolation(address(fiProxy));

        // Deploy Treasury via UUPS proxy
        address[] memory signers = new address[](3);
        signers[0] = signer1;
        signers[1] = signer2;
        signers[2] = signer3;

        Treasury treasuryImpl = new Treasury();
        ERC1967Proxy treasuryProxy = new ERC1967Proxy(
            address(treasuryImpl),
            abi.encodeCall(Treasury.initialize, (address(token), address(fundIsolation), signers, 2))
        );
        treasury = Treasury(address(treasuryProxy));

        // Distribute tokens
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = address(this);
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);

        // Register Treasury pool in FundIsolation with treasury as manager
        fundIsolation.registerPool(TREASURY_POOL_ID, "M1_Treasury", address(treasury));

        // Deposit tokens into Treasury pool
        token.approve(address(fundIsolation), Constants.TREASURY_ALLOCATION);
        fundIsolation.deposit(TREASURY_POOL_ID, Constants.TREASURY_ALLOCATION);
    }

    // ============ Initialize Tests ============

    function test_initialize_setsState() public view {
        assertEq(treasury.token(), address(token));
        assertEq(treasury.fundIsolation(), address(fundIsolation));
        assertEq(treasury.totalAllocation(), Constants.TREASURY_ALLOCATION);
        assertEq(treasury.threshold(), 2);
        assertEq(treasury.signerCount(), 3);
        assertTrue(treasury.isSigner(signer1));
        assertTrue(treasury.isSigner(signer2));
        assertTrue(treasury.isSigner(signer3));
        assertEq(treasury.signers(0), signer1);
        assertEq(treasury.signers(1), signer2);
        assertEq(treasury.signers(2), signer3);

        // Year budget = 300M * 5% = 15M OPC
        uint256 expectedBudget = Constants.TREASURY_ALLOCATION * Constants.MAX_ANNUAL_RELEASE_RATE / 10_000;
        assertEq(treasury.currentYearBudget(), expectedBudget);
        assertEq(treasury.currentYearSpent(), 0);
    }

    function test_initialize_revertsOnDoubleInit() public {
        address[] memory signers = new address[](2);
        signers[0] = signer1;
        signers[1] = signer2;

        vm.expectRevert();
        treasury.initialize(address(token), address(fundIsolation), signers, 2);
    }

    // ============ proposeSpending Tests ============

    function test_proposeSpending_createsProposal() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant for dev team");

        assertEq(proposalId, 0);
        assertEq(treasury.proposalCount(), 1);

        ITreasury.SpendingProposal memory proposal = treasury.getProposal(proposalId);
        assertEq(proposal.recipient, alice);
        assertEq(proposal.amount, amount);
        assertEq(keccak256(bytes(proposal.purpose)), keccak256(bytes("Grant for dev team")));
        assertEq(proposal.executeAfter, block.timestamp + 48 hours);
        assertEq(proposal.expiresAt, block.timestamp + 48 hours + 72 hours);
        assertEq(uint8(proposal.status), uint8(ITreasury.ProposalStatus.Pending));
        // Proposer is automatically a signer
        assertEq(proposal.signatures.length, 1);
        assertEq(proposal.signatures[0], signer1);
    }

    function test_proposeSpending_revertsNonSigner() public {
        vm.prank(alice);
        vm.expectRevert(ITreasury.NotSigner.selector);
        treasury.proposeSpending(alice, 1_000_000 * 1e18, "Grant");
    }

    function test_proposeSpending_revertsZeroAddress() public {
        vm.prank(signer1);
        vm.expectRevert(ITreasury.ZeroAddress.selector);
        treasury.proposeSpending(address(0), 1_000_000 * 1e18, "Grant");
    }

    function test_proposeSpending_revertsZeroAmount() public {
        vm.prank(signer1);
        vm.expectRevert(ITreasury.ZeroAmount.selector);
        treasury.proposeSpending(alice, 0, "Grant");
    }

    // ============ signProposal Tests ============

    function test_signProposal_addsSignature() public {
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, 1_000_000 * 1e18, "Grant");

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        ITreasury.SpendingProposal memory proposal = treasury.getProposal(proposalId);
        assertEq(proposal.signatures.length, 2);
        assertEq(proposal.signatures[1], signer2);
    }

    function test_signProposal_revertsAlreadySigned() public {
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, 1_000_000 * 1e18, "Grant");

        // signer1 already signed (proposer), try again
        vm.prank(signer1);
        vm.expectRevert(abi.encodeWithSelector(ITreasury.AlreadySigned.selector, signer1));
        treasury.signProposal(proposalId);
    }

    function test_signProposal_revertsNonSigner() public {
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, 1_000_000 * 1e18, "Grant");

        vm.prank(alice);
        vm.expectRevert(ITreasury.NotSigner.selector);
        treasury.signProposal(proposalId);
    }

    function test_signProposal_revertsExecutedProposal() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(proposalId);

        vm.prank(signer3);
        vm.expectRevert(ITreasury.ProposalAlreadyExecuted.selector);
        treasury.signProposal(proposalId);
    }

    function test_signProposal_revertsCancelledProposal() public {
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, 1_000_000 * 1e18, "Grant");

        vm.prank(signer2);
        treasury.cancelSpending(proposalId);

        vm.prank(signer3);
        vm.expectRevert(ITreasury.ProposalCancelled.selector);
        treasury.signProposal(proposalId);
    }

    // ============ executeSpending Tests ============

    function test_executeSpending_sendsTokens() public {
        uint256 amount = 1_000_000 * 1e18;
        uint256 aliceBalBefore = token.balanceOf(alice);

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant for dev team");

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        // Advance past timelock
        vm.warp(block.timestamp + 48 hours + 1);

        treasury.executeSpending(proposalId);

        assertEq(token.balanceOf(alice), aliceBalBefore + amount);
        assertEq(treasury.currentYearSpent(), amount);

        ITreasury.SpendingProposal memory proposal = treasury.getProposal(proposalId);
        assertEq(uint8(proposal.status), uint8(ITreasury.ProposalStatus.Executed));
    }

    function test_executeSpending_revertsIfBelowThreshold() public {
        uint256 amount = 1_000_000 * 1e18;

        // Only 1 signature (proposer), threshold is 2
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");

        vm.warp(block.timestamp + 48 hours + 1);

        vm.expectRevert(abi.encodeWithSelector(ITreasury.NotEnoughSignatures.selector, 2, 1));
        treasury.executeSpending(proposalId);
    }

    function test_executeSpending_revertsIfTimelockNotElapsed() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        // Don't advance time
        uint256 executeAfter = block.timestamp + 48 hours;
        vm.expectRevert(abi.encodeWithSelector(ITreasury.ProposalNotReady.selector, executeAfter));
        treasury.executeSpending(proposalId);
    }

    function test_executeSpending_revertsIfExpired() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        // Advance past execution window
        uint256 expiresAt = block.timestamp + 48 hours + 72 hours;
        vm.warp(expiresAt + 1);

        vm.expectRevert(abi.encodeWithSelector(ITreasury.ProposalExpired.selector, expiresAt));
        treasury.executeSpending(proposalId);
    }

    function test_executeSpending_revertsIfExceedsAnnualBudget() public {
        // Year budget = 300M * 5% = 15M OPC
        uint256 yearBudget = Constants.TREASURY_ALLOCATION * Constants.MAX_ANNUAL_RELEASE_RATE / 10_000;
        uint256 overAmount = yearBudget + 1;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, overAmount, "Too much");

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        vm.warp(block.timestamp + 48 hours + 1);

        vm.expectRevert(abi.encodeWithSelector(ITreasury.AnnualBudgetExceeded.selector, yearBudget, overAmount));
        treasury.executeSpending(proposalId);
    }

    function test_executeSpending_revertsIfAlreadyExecuted() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(proposalId);

        vm.expectRevert(ITreasury.ProposalAlreadyExecuted.selector);
        treasury.executeSpending(proposalId);
    }

    function test_executeSpending_revertsCancelledProposal() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        // Cancel
        vm.prank(signer1);
        treasury.cancelSpending(proposalId);

        vm.warp(block.timestamp + 48 hours + 1);

        vm.expectRevert(ITreasury.ProposalCancelled.selector);
        treasury.executeSpending(proposalId);
    }

    function test_executeSpending_tracksCumulativeSpending() public {
        uint256 amount1 = 5_000_000 * 1e18;
        uint256 amount2 = 3_000_000 * 1e18;

        // Proposal 1
        vm.prank(signer1);
        uint256 id1 = treasury.proposeSpending(alice, amount1, "Grant 1");
        vm.prank(signer2);
        treasury.signProposal(id1);
        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(id1);

        assertEq(treasury.currentYearSpent(), amount1);

        // Proposal 2
        vm.prank(signer1);
        uint256 id2 = treasury.proposeSpending(alice, amount2, "Grant 2");
        vm.prank(signer2);
        treasury.signProposal(id2);
        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(id2);

        assertEq(treasury.currentYearSpent(), amount1 + amount2);
    }

    // --- Red-team S3-F5 / H5 regression: stale signatures ---

    /// @notice A signature from a signer who has since been removed must not
    ///         count toward the threshold at execution time.
    /// @dev Before the H5 fix, executeSpending only checked
    ///      proposal.signatures.length >= threshold. A compromised signer who
    ///      signed a pending proposal and was later removed could still tip
    ///      the proposal over the threshold because the signature array was
    ///      frozen at proposal time.
    function test_executeSpending_rejectsStaleSignersAfterRemoval() public {
        uint256 amount = 1_000_000 * 1e18;

        // signer1 proposes, signer2 signs -> 2 signatures, threshold met.
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        // Concurrently schedule removal of signer2 via the 48h signer-change timelock.
        treasury.proposeRemoveSigner(signer2);

        // Advance past both the signer-change delay and the proposal timelock.
        vm.warp(block.timestamp + SIG_DELAY + 1);
        treasury.executeRemoveSigner(signer2);

        // Sanity: the signer set no longer includes signer2; signer1 alone is valid.
        assertFalse(treasury.isSigner(signer2));
        assertTrue(treasury.isSigner(signer1));
        assertTrue(treasury.isSigner(signer3));

        // Stored proposal signatures are still [signer1, signer2], length 2.
        // Under the H5 fix, execute() re-validates each entry; only signer1
        // counts, so we fall below the threshold of 2.
        vm.expectRevert(abi.encodeWithSelector(ITreasury.NotEnoughSignatures.selector, 2, 1));
        treasury.executeSpending(proposalId);
    }

    /// @notice After stale signatures are rejected, signer3 can sign to
    ///         revive the proposal — demonstrates the fix is recoverable.
    function test_executeSpending_recoversAfterStaleSignerRemoved() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");
        vm.prank(signer2);
        treasury.signProposal(proposalId);

        treasury.proposeRemoveSigner(signer2);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        treasury.executeRemoveSigner(signer2);

        // signer3 adds a fresh valid signature.
        vm.prank(signer3);
        treasury.signProposal(proposalId);

        // Now re-validated count is 2 (signer1 + signer3) >= threshold 2.
        treasury.executeSpending(proposalId);
        assertEq(token.balanceOf(alice), amount);
    }

    // ============ cancelSpending Tests ============

    function test_cancelSpending_cancelsProposal() public {
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, 1_000_000 * 1e18, "Grant");

        vm.prank(signer2);
        treasury.cancelSpending(proposalId);

        ITreasury.SpendingProposal memory proposal = treasury.getProposal(proposalId);
        assertEq(uint8(proposal.status), uint8(ITreasury.ProposalStatus.Cancelled));
    }

    function test_cancelSpending_revertsNonSigner() public {
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, 1_000_000 * 1e18, "Grant");

        vm.prank(alice);
        vm.expectRevert(ITreasury.NotSigner.selector);
        treasury.cancelSpending(proposalId);
    }

    function test_cancelSpending_revertsAlreadyExecuted() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");
        vm.prank(signer2);
        treasury.signProposal(proposalId);
        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(proposalId);

        vm.prank(signer1);
        vm.expectRevert(ITreasury.ProposalAlreadyExecuted.selector);
        treasury.cancelSpending(proposalId);
    }

    function test_cancelSpending_revertsAlreadyCancelled() public {
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, 1_000_000 * 1e18, "Grant");

        vm.prank(signer1);
        treasury.cancelSpending(proposalId);

        vm.prank(signer2);
        vm.expectRevert(ITreasury.ProposalCancelled.selector);
        treasury.cancelSpending(proposalId);
    }

    // ============ Annual Budget Tests ============

    function test_annualBudget_resetsAfterYear() public {
        uint256 yearBudget = Constants.TREASURY_ALLOCATION * Constants.MAX_ANNUAL_RELEASE_RATE / 10_000;

        // Spend some of the budget
        uint256 amount = 5_000_000 * 1e18;
        vm.prank(signer1);
        uint256 id = treasury.proposeSpending(alice, amount, "Grant");
        vm.prank(signer2);
        treasury.signProposal(id);
        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(id);

        assertEq(treasury.currentYearSpent(), amount);

        // Advance 1 year
        vm.warp(treasury.yearStartTime() + 365 days);

        treasury.resetAnnualBudget();

        assertEq(treasury.currentYearSpent(), 0);
        // M7 fix: budget is always based on totalAllocation, not pool balance
        uint256 expectedNewBudget = Constants.TREASURY_ALLOCATION * Constants.MAX_ANNUAL_RELEASE_RATE / 10_000;
        assertEq(treasury.currentYearBudget(), expectedNewBudget);
    }

    // --- Red-team M7 / S3-F9 regression: resetAnnualBudget uses totalAllocation, not pool balance ---

    /// @notice Depositing extra OPC into the Treasury pool must NOT inflate the annual budget.
    /// @dev Before the M7 fix, resetAnnualBudget used IFundIsolation.getPoolBalance which
    ///      anyone could inflate by depositing OPC. Now it uses the fixed totalAllocation.
    function test_M7_resetAnnualBudget_notInflatedByDeposits() public {
        uint256 expectedBudget = Constants.TREASURY_ALLOCATION * Constants.MAX_ANNUAL_RELEASE_RATE / 10_000;

        // Verify initial budget matches
        assertEq(treasury.currentYearBudget(), expectedBudget);

        // Someone deposits extra OPC into the Treasury pool to try inflating the budget.
        // Transfer tokens to alice first, then alice deposits.
        uint256 extraDeposit = 100_000_000 * 1e18; // 100M extra
        token.transfer(alice, extraDeposit);
        vm.prank(alice);
        token.approve(address(fundIsolation), extraDeposit);
        vm.prank(alice);
        fundIsolation.deposit(TREASURY_POOL_ID, extraDeposit);

        // Pool balance is now 300M + 100M = 400M
        assertEq(
            fundIsolation.getPoolBalance(TREASURY_POOL_ID),
            Constants.TREASURY_ALLOCATION + extraDeposit
        );

        // Advance 1 year and reset
        vm.warp(treasury.yearStartTime() + 365 days);
        treasury.resetAnnualBudget();

        // Budget must still be based on 300M totalAllocation, NOT the 400M pool balance
        assertEq(treasury.currentYearBudget(), expectedBudget);
        // Verify it's NOT the inflated value
        uint256 inflatedBudget = (Constants.TREASURY_ALLOCATION + extraDeposit) * Constants.MAX_ANNUAL_RELEASE_RATE / 10_000;
        assertTrue(treasury.currentYearBudget() < inflatedBudget);
    }

    function test_annualBudget_revertsBeforeYearEnd() public {
        // resetAnnualBudget should revert or be a no-op before a year has passed
        // Since the year hasn't elapsed, it should revert
        vm.warp(block.timestamp + 364 days);
        vm.expectRevert(); // Year not elapsed
        treasury.resetAnnualBudget();
    }

    // ============ Signer Management Tests (red-team C6: 2-step + 48h timelock) ============

    uint256 internal constant SIG_DELAY = 48 hours;

    function test_addSigner_works() public {
        address newSigner = makeAddr("newSigner");

        treasury.proposeAddSigner(newSigner);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        treasury.executeAddSigner(newSigner);

        assertTrue(treasury.isSigner(newSigner));
        assertEq(treasury.signerCount(), 4);
        assertEq(treasury.signers(3), newSigner);
    }

    function test_addSigner_revertsNonOwner() public {
        address newSigner = makeAddr("newSigner");

        vm.prank(signer1);
        vm.expectRevert();
        treasury.proposeAddSigner(newSigner);
    }

    function test_addSigner_revertsZeroAddress() public {
        vm.expectRevert(ITreasury.ZeroAddress.selector);
        treasury.proposeAddSigner(address(0));
    }

    function test_addSigner_revertsDuplicate() public {
        vm.expectRevert(abi.encodeWithSelector(ITreasury.SignerAlreadyExists.selector, signer1));
        treasury.proposeAddSigner(signer1);
    }

    // Red-team C6 regression: execute before delay must revert.
    function test_addSigner_revertsIfExecuteBeforeDelay() public {
        address newSigner = makeAddr("newSigner");
        treasury.proposeAddSigner(newSigner);
        // Execute immediately (no warp) — must revert with SignerChangeNotReady.
        vm.expectRevert();
        treasury.executeAddSigner(newSigner);
    }

    function test_addSigner_revertsIfNotProposed() public {
        vm.expectRevert();
        treasury.executeAddSigner(makeAddr("noProposal"));
    }

    function test_addSigner_cancellable() public {
        address newSigner = makeAddr("newSigner");
        treasury.proposeAddSigner(newSigner);
        treasury.cancelAddSigner(newSigner);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        vm.expectRevert();
        treasury.executeAddSigner(newSigner);
    }

    function test_removeSigner_works() public {
        treasury.proposeRemoveSigner(signer3);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        treasury.executeRemoveSigner(signer3);

        assertFalse(treasury.isSigner(signer3));
        assertEq(treasury.signerCount(), 2);
    }

    function test_removeSigner_revertsNonOwner() public {
        vm.prank(signer1);
        vm.expectRevert();
        treasury.proposeRemoveSigner(signer3);
    }

    function test_removeSigner_revertsMinimumSigners() public {
        // Remove one signer -> 2 remain. Propose another -> schedule ok,
        // but execute must revert (minimum 2 signers required).
        treasury.proposeRemoveSigner(signer3);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        treasury.executeRemoveSigner(signer3);

        treasury.proposeRemoveSigner(signer2);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        vm.expectRevert(abi.encodeWithSelector(ITreasury.MinimumSignersRequired.selector, 2));
        treasury.executeRemoveSigner(signer2);
    }

    function test_removeSigner_revertsIfThresholdInvalid() public {
        // Schedule + execute updateThreshold(3) first.
        treasury.proposeUpdateThreshold(3);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        treasury.executeUpdateThreshold(3);

        // Now propose + execute removeSigner(signer3) — should revert at execute.
        treasury.proposeRemoveSigner(signer3);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        vm.expectRevert(abi.encodeWithSelector(ITreasury.InvalidThreshold.selector, 3, 2));
        treasury.executeRemoveSigner(signer3);
    }

    function test_removeSigner_revertsSignerNotFound() public {
        vm.expectRevert(abi.encodeWithSelector(ITreasury.SignerNotFound.selector, alice));
        treasury.proposeRemoveSigner(alice);
    }

    function test_updateThreshold_works() public {
        treasury.proposeUpdateThreshold(3);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        treasury.executeUpdateThreshold(3);
        assertEq(treasury.threshold(), 3);
    }

    function test_updateThreshold_revertsNonOwner() public {
        vm.prank(signer1);
        vm.expectRevert();
        treasury.proposeUpdateThreshold(3);
    }

    function test_updateThreshold_revertsInvalid() public {
        // threshold 0 -> propose must revert
        vm.expectRevert(abi.encodeWithSelector(ITreasury.InvalidThreshold.selector, 0, 3));
        treasury.proposeUpdateThreshold(0);

        // threshold > signerCount -> propose must revert
        vm.expectRevert(abi.encodeWithSelector(ITreasury.InvalidThreshold.selector, 4, 3));
        treasury.proposeUpdateThreshold(4);
    }

    function test_updateThreshold_revertsBeforeDelay() public {
        treasury.proposeUpdateThreshold(3);
        vm.expectRevert();
        treasury.executeUpdateThreshold(3);
    }

    // ============ View Functions Tests ============

    function test_constants() public view {
        assertEq(treasury.MAX_ANNUAL_RELEASE_RATE(), Constants.MAX_ANNUAL_RELEASE_RATE);
        assertEq(treasury.RATE_DENOMINATOR(), 10_000);
        assertEq(treasury.TIMELOCK(), 48 hours);
        assertEq(treasury.EXECUTION_WINDOW(), 72 hours);
    }

    function test_proposalCount_increments() public {
        assertEq(treasury.proposalCount(), 0);

        vm.prank(signer1);
        treasury.proposeSpending(alice, 1_000_000 * 1e18, "Grant 1");
        assertEq(treasury.proposalCount(), 1);

        vm.prank(signer2);
        treasury.proposeSpending(alice, 2_000_000 * 1e18, "Grant 2");
        assertEq(treasury.proposalCount(), 2);
    }

    // ============ Events Tests ============

    function test_proposeSpending_emitsEvent() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        vm.expectEmit(true, true, false, true);
        emit ITreasury.SpendingProposed(0, alice, amount, "Grant", block.timestamp + 48 hours);
        treasury.proposeSpending(alice, amount, "Grant");
    }

    function test_executeSpending_emitsEvent() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");
        vm.prank(signer2);
        treasury.signProposal(proposalId);

        vm.warp(block.timestamp + 48 hours + 1);

        vm.expectEmit(true, false, false, false);
        emit ITreasury.SpendingExecuted(proposalId);
        treasury.executeSpending(proposalId);
    }

    function test_cancelSpending_emitsEvent() public {
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, 1_000_000 * 1e18, "Grant");

        vm.prank(signer2);
        vm.expectEmit(true, false, false, false);
        emit ITreasury.SpendingCancelled(proposalId);
        treasury.cancelSpending(proposalId);
    }

    function test_addSigner_emitsEvent() public {
        address newSigner = makeAddr("newSigner");
        treasury.proposeAddSigner(newSigner);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        vm.expectEmit(true, false, false, false);
        emit ITreasury.SignerAdded(newSigner);
        treasury.executeAddSigner(newSigner);
    }

    function test_removeSigner_emitsEvent() public {
        treasury.proposeRemoveSigner(signer3);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        vm.expectEmit(true, false, false, false);
        emit ITreasury.SignerRemoved(signer3);
        treasury.executeRemoveSigner(signer3);
    }

    function test_updateThreshold_emitsEvent() public {
        treasury.proposeUpdateThreshold(3);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        vm.expectEmit(false, false, false, true);
        emit ITreasury.ThresholdUpdated(2, 3);
        treasury.executeUpdateThreshold(3);
    }

    function test_annualBudgetReset_emitsEvent() public {
        vm.warp(treasury.yearStartTime() + 365 days);
        vm.expectEmit(false, false, false, true);
        uint256 expectedBudget = Constants.TREASURY_ALLOCATION * Constants.MAX_ANNUAL_RELEASE_RATE / 10_000;
        emit ITreasury.AnnualBudgetReset(2, expectedBudget);
        treasury.resetAnnualBudget();
    }

    // ============ Initialize Validation Tests ============

    function test_initialize_revertsZeroToken() public {
        address[] memory _signers = new address[](2);
        _signers[0] = signer1;
        _signers[1] = signer2;

        Treasury impl = new Treasury();
        vm.expectRevert(ITreasury.ZeroAddress.selector);
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(Treasury.initialize, (address(0), address(fundIsolation), _signers, 2))
        );
    }

    function test_initialize_revertsZeroFundIsolation() public {
        address[] memory _signers = new address[](2);
        _signers[0] = signer1;
        _signers[1] = signer2;

        Treasury impl = new Treasury();
        vm.expectRevert(ITreasury.ZeroAddress.selector);
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(Treasury.initialize, (address(token), address(0), _signers, 2))
        );
    }

    function test_initialize_revertsTooFewSigners() public {
        address[] memory _signers = new address[](1);
        _signers[0] = signer1;

        Treasury impl = new Treasury();
        vm.expectRevert(abi.encodeWithSelector(ITreasury.MinimumSignersRequired.selector, 2));
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(Treasury.initialize, (address(token), address(fundIsolation), _signers, 1))
        );
    }

    function test_initialize_revertsThresholdZero() public {
        address[] memory _signers = new address[](2);
        _signers[0] = signer1;
        _signers[1] = signer2;

        Treasury impl = new Treasury();
        vm.expectRevert(abi.encodeWithSelector(ITreasury.InvalidThreshold.selector, 0, 2));
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(Treasury.initialize, (address(token), address(fundIsolation), _signers, 0))
        );
    }

    function test_initialize_revertsThresholdTooHigh() public {
        address[] memory _signers = new address[](2);
        _signers[0] = signer1;
        _signers[1] = signer2;

        Treasury impl = new Treasury();
        vm.expectRevert(abi.encodeWithSelector(ITreasury.InvalidThreshold.selector, 3, 2));
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(Treasury.initialize, (address(token), address(fundIsolation), _signers, 3))
        );
    }

    function test_initialize_revertsZeroAddressSigner() public {
        address[] memory _signers = new address[](2);
        _signers[0] = signer1;
        _signers[1] = address(0);

        Treasury impl = new Treasury();
        vm.expectRevert(ITreasury.ZeroAddress.selector);
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(Treasury.initialize, (address(token), address(fundIsolation), _signers, 2))
        );
    }

    function test_initialize_revertsDuplicateSigner() public {
        address[] memory _signers = new address[](2);
        _signers[0] = signer1;
        _signers[1] = signer1;

        Treasury impl = new Treasury();
        vm.expectRevert(abi.encodeWithSelector(ITreasury.SignerAlreadyExists.selector, signer1));
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(Treasury.initialize, (address(token), address(fundIsolation), _signers, 2))
        );
    }

    // ============ Execution Boundary Tests ============

    function test_executeSpending_atExactTimelockBoundary() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");
        vm.prank(signer2);
        treasury.signProposal(proposalId);

        ITreasury.SpendingProposal memory proposal = treasury.getProposal(proposalId);

        // Warp to exact executeAfter (boundary: `<` check, so AT boundary should succeed)
        vm.warp(proposal.executeAfter);
        treasury.executeSpending(proposalId);

        assertEq(uint8(treasury.getProposal(proposalId).status), uint8(ITreasury.ProposalStatus.Executed));
    }

    function test_executeSpending_atExactExpiryBoundary() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");
        vm.prank(signer2);
        treasury.signProposal(proposalId);

        ITreasury.SpendingProposal memory proposal = treasury.getProposal(proposalId);

        // Warp to exact expiresAt (boundary: `>` check, so AT boundary should succeed)
        vm.warp(proposal.expiresAt);
        treasury.executeSpending(proposalId);

        assertEq(uint8(treasury.getProposal(proposalId).status), uint8(ITreasury.ProposalStatus.Executed));
    }

    // ============ Signer Swap-and-Pop Tests ============

    function test_removeSigner_removesFirstSigner() public {
        treasury.proposeRemoveSigner(signer1);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        treasury.executeRemoveSigner(signer1);

        assertFalse(treasury.isSigner(signer1));
        assertEq(treasury.signerCount(), 2);
        // After swap: signer3 moved to index 0, signer2 at index 1
        assertTrue(treasury.isSigner(signer2));
        assertTrue(treasury.isSigner(signer3));
    }

    function test_removeSigner_removesMiddleSigner() public {
        treasury.proposeRemoveSigner(signer2);
        vm.warp(block.timestamp + SIG_DELAY + 1);
        treasury.executeRemoveSigner(signer2);

        assertFalse(treasury.isSigner(signer2));
        assertEq(treasury.signerCount(), 2);
        assertTrue(treasury.isSigner(signer1));
        assertTrue(treasury.isSigner(signer3));
    }

    function test_executeSpending_withExactThresholdSignatures() public {
        // threshold is 2, get exactly 2 signatures (proposer + 1)
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");
        vm.prank(signer2);
        treasury.signProposal(proposalId);

        // sigCount == threshold (2 == 2), should succeed
        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(proposalId);
        assertEq(uint8(treasury.getProposal(proposalId).status), uint8(ITreasury.ProposalStatus.Executed));
    }

    function test_executeSpending_revertsOneBelowTimelockBoundary() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Grant");
        vm.prank(signer2);
        treasury.signProposal(proposalId);

        ITreasury.SpendingProposal memory proposal = treasury.getProposal(proposalId);

        // 1 second before executeAfter
        vm.warp(proposal.executeAfter - 1);
        vm.expectRevert(abi.encodeWithSelector(ITreasury.ProposalNotReady.selector, proposal.executeAfter));
        treasury.executeSpending(proposalId);
    }

    // ============ M14: proposeSpendingFrom (multi-pool) Tests ============

    bytes32 constant PROMOTION_POOL_ID = keccak256("Growth_Promotion");

    /// @notice proposeSpendingFrom targets a specific pool and executeSpending withdraws from it.
    function test_M14_proposeSpendingFrom_withdrawsFromTargetPool() public {
        // Register a second pool managed by Treasury and deposit into it
        fundIsolation.registerPool(PROMOTION_POOL_ID, "Growth_Promotion", address(treasury));
        uint256 depositAmount = 50_000_000 * 1e18;
        token.approve(address(fundIsolation), depositAmount);
        fundIsolation.deposit(PROMOTION_POOL_ID, depositAmount);

        uint256 spendAmount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpendingFrom(alice, spendAmount, "Promotion grant", PROMOTION_POOL_ID);

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(proposalId);

        // alice received tokens
        assertEq(token.balanceOf(alice), spendAmount);
        // Promotion pool balance decreased
        assertEq(fundIsolation.getPoolBalance(PROMOTION_POOL_ID), depositAmount - spendAmount);
        // Treasury pool balance unchanged
        assertEq(fundIsolation.getPoolBalance(TREASURY_POOL_ID), Constants.TREASURY_ALLOCATION);
    }

    /// @notice proposeSpendingFrom with zero poolId must revert.
    function test_M14_proposeSpendingFrom_revertsZeroPoolId() public {
        vm.prank(signer1);
        vm.expectRevert(ITreasury.ZeroAmount.selector);
        treasury.proposeSpendingFrom(alice, 1_000_000 * 1e18, "Grant", bytes32(0));
    }

    /// @notice Default proposeSpending still uses TREASURY_POOL_ID (backward compat).
    function test_M14_proposeSpending_defaultPoolIdIsTrasuryPool() public {
        uint256 amount = 1_000_000 * 1e18;

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(alice, amount, "Default pool");

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(proposalId);

        // Withdrew from Treasury pool
        assertEq(fundIsolation.getPoolBalance(TREASURY_POOL_ID), Constants.TREASURY_ALLOCATION - amount);
        assertEq(token.balanceOf(alice), amount);
    }

    /// @notice proposeSpendingFrom reverts for non-signer callers.
    function test_M14_proposeSpendingFrom_revertsNonSigner() public {
        vm.prank(alice);
        vm.expectRevert(ITreasury.NotSigner.selector);
        treasury.proposeSpendingFrom(alice, 1_000_000 * 1e18, "Grant", TREASURY_POOL_ID);
    }

    /// @notice Annual budget applies across all pools' spending.
    function test_M14_annualBudget_appliesAcrossAllPools() public {
        // Register Promotion pool
        fundIsolation.registerPool(PROMOTION_POOL_ID, "Growth_Promotion", address(treasury));
        token.approve(address(fundIsolation), 50_000_000 * 1e18);
        fundIsolation.deposit(PROMOTION_POOL_ID, 50_000_000 * 1e18);

        uint256 yearBudget = treasury.currentYearBudget();

        // Spend almost all budget from Treasury pool
        vm.prank(signer1);
        uint256 pid1 = treasury.proposeSpending(alice, yearBudget - 1, "Big spend");
        vm.prank(signer2);
        treasury.signProposal(pid1);
        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(pid1);

        // Now try spending 2 from Promotion pool — exceeds annual budget
        vm.prank(signer1);
        uint256 pid2 = treasury.proposeSpendingFrom(alice, 2, "Over budget", PROMOTION_POOL_ID);
        vm.prank(signer2);
        treasury.signProposal(pid2);
        vm.warp(block.timestamp + 48 hours + 1);

        vm.expectRevert(abi.encodeWithSelector(ITreasury.AnnualBudgetExceeded.selector, 1, 2));
        treasury.executeSpending(pid2);
    }

    // --- RH1: UUPS upgrade execution window tests ---

    /// @notice RH1: schedule upgrade, warp past readyAt + UPGRADE_EXECUTION_WINDOW → revert UpgradeExpired
    function test_RH1_upgradeExpired_reverts() public {
        Treasury newImpl = new Treasury();
        treasury.scheduleUpgrade(address(newImpl));
        // Warp past the full execution window: UPGRADE_DELAY + UPGRADE_EXECUTION_WINDOW + 1
        vm.warp(block.timestamp + treasury.UPGRADE_DELAY() + treasury.UPGRADE_EXECUTION_WINDOW() + 1);
        vm.expectRevert(ITreasury.UpgradeExpired.selector);
        treasury.upgradeToAndCall(address(newImpl), "");
    }

    /// @notice RH1: schedule upgrade, warp to readyAt + 1 → upgrade succeeds
    function test_RH1_upgradeWithinWindow_succeeds() public {
        Treasury newImpl = new Treasury();
        treasury.scheduleUpgrade(address(newImpl));
        // Warp to exactly readyAt + 1 (within execution window)
        vm.warp(block.timestamp + treasury.UPGRADE_DELAY() + 1);
        treasury.upgradeToAndCall(address(newImpl), "");
    }

    /// @notice RH1: schedule upgrade, warp to readyAt + UPGRADE_EXECUTION_WINDOW + 1 → revert UpgradeExpired
    function test_RH1_upgradeAfterWindow_reverts() public {
        Treasury newImpl = new Treasury();
        treasury.scheduleUpgrade(address(newImpl));
        // Warp to exactly one second past the execution window end
        vm.warp(block.timestamp + treasury.UPGRADE_DELAY() + treasury.UPGRADE_EXECUTION_WINDOW() + 1);
        vm.expectRevert(ITreasury.UpgradeExpired.selector);
        treasury.upgradeToAndCall(address(newImpl), "");
    }
}

