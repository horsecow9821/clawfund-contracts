// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {Treasury} from "../../src/treasury/Treasury.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {ITreasury} from "../../src/interfaces/ITreasury.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

/// @title Treasury Invariant Handler
contract TreasuryHandler is Test {
    Treasury public treasury;
    address public signer1;
    address public signer2;
    address public recipient;

    uint256 public proposalsCreated;

    constructor(Treasury _treasury, address _s1, address _s2, address _recipient) {
        treasury = _treasury;
        signer1 = _s1;
        signer2 = _s2;
        recipient = _recipient;
    }

    function proposeAndExecute(uint256 amount) external {
        uint256 budget = treasury.currentYearBudget();
        uint256 spent = treasury.currentYearSpent();
        uint256 remaining = budget - spent;
        if (remaining == 0) return;

        amount = bound(amount, 1, remaining);

        vm.prank(signer1);
        uint256 pid = treasury.proposeSpending(recipient, amount, "handler");
        proposalsCreated++;

        vm.prank(signer2);
        treasury.signProposal(pid);

        vm.warp(block.timestamp + 48 hours + 1);

        treasury.executeSpending(pid);
    }

    function proposeOnly(uint256 amount) external {
        amount = bound(amount, 1, 1_000_000 * 1e18);

        vm.prank(signer1);
        treasury.proposeSpending(recipient, amount, "pending");
        proposalsCreated++;
    }
}

contract TreasuryInvariantTest is Test {
    OPCToken public token;
    FundIsolation public fundIsolation;
    Treasury public treasury;
    TreasuryHandler public handler;
    address public signer1;
    address public signer2;
    address public recipient;

    bytes32 constant TREASURY_POOL_ID = keccak256("M1_Treasury");

    function setUp() public {
        signer1 = makeAddr("signer1");
        signer2 = makeAddr("signer2");
        recipient = makeAddr("recipient");

        token = new OPCToken();

        FundIsolation fiImpl = new FundIsolation();
        ERC1967Proxy fiProxy = new ERC1967Proxy(
            address(fiImpl), abi.encodeCall(FundIsolation.initialize, (address(token), address(this), 48 hours))
        );
        fundIsolation = FundIsolation(address(fiProxy));

        address[] memory signers = new address[](2);
        signers[0] = signer1;
        signers[1] = signer2;

        Treasury treasuryImpl = new Treasury();
        ERC1967Proxy treasuryProxy = new ERC1967Proxy(
            address(treasuryImpl),
            abi.encodeCall(Treasury.initialize, (address(token), address(fundIsolation), signers, 2))
        );
        treasury = Treasury(address(treasuryProxy));

        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = address(this);
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);

        fundIsolation.registerPool(TREASURY_POOL_ID, "M1_Treasury", address(treasury));
        token.approve(address(fundIsolation), Constants.TREASURY_ALLOCATION);
        fundIsolation.deposit(TREASURY_POOL_ID, Constants.TREASURY_ALLOCATION);

        handler = new TreasuryHandler(treasury, signer1, signer2, recipient);
        targetContract(address(handler));
    }

    /// @notice currentYearSpent never exceeds currentYearBudget
    function invariant_spentNeverExceedsAnnualBudget() public view {
        assertLe(treasury.currentYearSpent(), treasury.currentYearBudget());
    }

    /// @notice Annual budget is always 5% of initial allocation (in year 1)
    function invariant_budgetIsCorrectPercentage() public view {
        uint256 expectedBudget = Constants.TREASURY_ALLOCATION * Constants.MAX_ANNUAL_RELEASE_RATE / 10_000;
        assertEq(treasury.currentYearBudget(), expectedBudget);
    }

    /// @notice Proposal state is consistent with signature count
    function invariant_proposalStateIsConsistent() public view {
        uint256 count = treasury.proposalCount();
        uint256 signerTotal = treasury.signerCount();
        uint256 thresh = treasury.threshold();

        for (uint256 i; i < count; i++) {
            ITreasury.SpendingProposal memory p = treasury.getProposal(i);
            uint256 sigCount = p.signatures.length;

            // If executed, must have had enough signatures
            if (p.status == ITreasury.ProposalStatus.Executed) {
                assertGe(sigCount, thresh);
            }

            // If still pending, has not reached threshold
            if (p.status == ITreasury.ProposalStatus.Pending) {
                assertLt(sigCount, thresh);
            }

            // Signature count can never exceed total signers
            assertLe(sigCount, signerTotal);
        }
    }
}
