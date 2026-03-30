// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {Treasury} from "../../src/treasury/Treasury.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract TreasuryFuzzTest is Test {
    OPCToken public token;
    FundIsolation public fundIsolation;
    Treasury public treasury;
    address public signer1;
    address public signer2;
    address public recipient;

    bytes32 constant TREASURY_POOL_ID = keccak256("M1_Treasury");

    function setUp() public {
        signer1 = makeAddr("signer1");
        signer2 = makeAddr("signer2");
        recipient = makeAddr("recipient");

        token = new OPCToken();

        // Deploy FundIsolation via UUPS proxy
        FundIsolation fiImpl = new FundIsolation();
        ERC1967Proxy fiProxy = new ERC1967Proxy(
            address(fiImpl), abi.encodeCall(FundIsolation.initialize, (address(token), address(this), 48 hours))
        );
        fundIsolation = FundIsolation(address(fiProxy));

        // Deploy Treasury via UUPS proxy
        address[] memory signers = new address[](2);
        signers[0] = signer1;
        signers[1] = signer2;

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

        // Register Treasury pool and deposit
        fundIsolation.registerPool(TREASURY_POOL_ID, "M1_Treasury", address(treasury));
        token.approve(address(fundIsolation), Constants.TREASURY_ALLOCATION);
        fundIsolation.deposit(TREASURY_POOL_ID, Constants.TREASURY_ALLOCATION);
    }

    /// @notice Spending any valid amount within annual budget succeeds and doesn't exceed 5% cap
    function testFuzz_spendingNeverExceedsAnnualBudget(uint256 amount) public {
        uint256 budget = treasury.currentYearBudget();
        amount = bound(amount, 1, budget);

        // Propose
        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(recipient, amount, "fuzz test");

        // Sign
        vm.prank(signer2);
        treasury.signProposal(proposalId);

        // Warp past timelock
        vm.warp(block.timestamp + 48 hours + 1);

        // Execute
        treasury.executeSpending(proposalId);

        assertEq(treasury.currentYearSpent(), amount);
        assertLe(treasury.currentYearSpent(), treasury.currentYearBudget());
    }

    /// @notice Spending exceeding annual budget reverts
    function testFuzz_spendingExceedingBudget_reverts(uint256 amount) public {
        uint256 budget = treasury.currentYearBudget();
        amount = bound(amount, budget + 1, Constants.TREASURY_ALLOCATION);

        vm.prank(signer1);
        uint256 proposalId = treasury.proposeSpending(recipient, amount, "too much");

        vm.prank(signer2);
        treasury.signProposal(proposalId);

        vm.warp(block.timestamp + 48 hours + 1);

        vm.expectRevert();
        treasury.executeSpending(proposalId);
    }

    /// @notice Multiple proposals: cumulative spending stays within budget
    function testFuzz_cumulativeSpending_withinBudget(uint256 amount1, uint256 amount2) public {
        uint256 budget = treasury.currentYearBudget();
        amount1 = bound(amount1, 1, budget / 2);
        amount2 = bound(amount2, 1, budget / 2);

        // First proposal
        vm.prank(signer1);
        uint256 pid1 = treasury.proposeSpending(recipient, amount1, "p1");
        vm.prank(signer2);
        treasury.signProposal(pid1);
        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(pid1);

        // Second proposal
        vm.prank(signer1);
        uint256 pid2 = treasury.proposeSpending(recipient, amount2, "p2");
        vm.prank(signer2);
        treasury.signProposal(pid2);
        vm.warp(block.timestamp + 48 hours + 1);
        treasury.executeSpending(pid2);

        assertEq(treasury.currentYearSpent(), amount1 + amount2);
        assertLe(treasury.currentYearSpent(), budget);
    }
}
