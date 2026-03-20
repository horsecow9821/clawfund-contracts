// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract FundIsolationFuzzTest is Test {
    OPCToken public token;
    FundIsolation public isolation;

    address public deployer;
    address public multisig;
    address public manager;

    bytes32 public poolId;

    uint256 public constant TIMELOCK = 48 hours;

    function setUp() public {
        deployer = address(this);
        multisig = makeAddr("multisig");
        manager = makeAddr("manager");

        // Deploy OPCToken
        token = new OPCToken();

        // Deploy FundIsolation via UUPS proxy
        FundIsolation impl = new FundIsolation();
        bytes memory initData =
            abi.encodeCall(FundIsolation.initialize, (address(token), multisig, TIMELOCK));
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        isolation = FundIsolation(address(proxy));

        // Register a test pool (deployer is owner)
        poolId = keccak256(abi.encodePacked("FuzzPool"));
        isolation.registerPool(poolId, "FuzzPool", manager);

        // Distribute all tokens to deployer for testing
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = deployer;
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);
    }

    /// @notice Depositing then withdrawing the same amount leaves the pool balance at zero
    ///         and the depositor's token balance unchanged.
    function testFuzz_depositWithdrawPreservesTotal(uint256 amount) public {
        uint256 deployerBalance = token.balanceOf(deployer);
        amount = bound(amount, 1, deployerBalance);

        // Approve and deposit
        token.approve(address(isolation), amount);
        isolation.deposit(poolId, amount);

        assertEq(isolation.getPoolBalance(poolId), amount);

        // Withdraw back to deployer (only manager can withdraw)
        vm.prank(manager);
        isolation.withdraw(poolId, deployer, amount);

        assertEq(isolation.getPoolBalance(poolId), 0);
        assertEq(token.balanceOf(deployer), deployerBalance);
    }

    /// @notice Two sequential deposits of amounts a and b result in pool balance of a + b.
    function testFuzz_multipleDepositsAccumulate(uint256 a, uint256 b) public {
        uint256 deployerBalance = token.balanceOf(deployer);
        // Ensure a + b doesn't overflow and both fit within balance
        a = bound(a, 1, deployerBalance / 2);
        b = bound(b, 1, deployerBalance - a);

        token.approve(address(isolation), a + b);

        isolation.deposit(poolId, a);
        assertEq(isolation.getPoolBalance(poolId), a);

        isolation.deposit(poolId, b);
        assertEq(isolation.getPoolBalance(poolId), a + b);
    }

    /// @notice Withdrawing more than the deposited amount always reverts.
    function testFuzz_withdrawNeverExceedsBalance(uint256 deposit, uint256 withdraw) public {
        uint256 deployerBalance = token.balanceOf(deployer);
        deposit = bound(deposit, 1, deployerBalance);
        // Ensure withdrawal strictly exceeds deposit
        withdraw = bound(withdraw, deposit + 1, type(uint128).max);

        token.approve(address(isolation), deposit);
        isolation.deposit(poolId, deposit);

        vm.prank(manager);
        vm.expectRevert();
        isolation.withdraw(poolId, deployer, withdraw);
    }
}
