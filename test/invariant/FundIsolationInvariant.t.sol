// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {IFundIsolation} from "../../src/interfaces/IFundIsolation.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

/// @title FundIsolation Invariant: sum of all pool balances ≤ contract token balance
contract FundIsolationHandler is Test {
    OPCToken public token;
    FundIsolation public fundIsolation;
    bytes32[] public poolIds;
    address public depositor;

    constructor(OPCToken _token, FundIsolation _fi, bytes32[] memory _poolIds, address _depositor) {
        token = _token;
        fundIsolation = _fi;
        poolIds = _poolIds;
        depositor = _depositor;
    }

    function deposit(uint256 poolSeed, uint256 amount) external {
        bytes32 poolId = poolIds[poolSeed % poolIds.length];
        uint256 balance = token.balanceOf(depositor);
        if (balance == 0) return;
        amount = bound(amount, 1, balance);

        vm.startPrank(depositor);
        token.approve(address(fundIsolation), amount);
        fundIsolation.deposit(poolId, amount);
        vm.stopPrank();
    }

    function withdraw(uint256 poolSeed, uint256 amount) external {
        bytes32 poolId = poolIds[poolSeed % poolIds.length];
        IFundIsolation.Pool memory pool = fundIsolation.getPool(poolId);
        if (pool.balance == 0) return;
        amount = bound(amount, 1, pool.balance);

        vm.prank(pool.manager);
        fundIsolation.withdraw(poolId, depositor, amount);
    }
}

contract FundIsolationInvariantTest is Test {
    OPCToken public token;
    FundIsolation public fundIsolation;
    FundIsolationHandler public handler;

    bytes32 public poolA;
    bytes32 public poolB;
    bytes32 public poolC;
    bytes32[] public allPoolIds;

    address public managerA;
    address public managerB;
    address public managerC;
    address public depositor;

    function setUp() public {
        managerA = makeAddr("managerA");
        managerB = makeAddr("managerB");
        managerC = makeAddr("managerC");
        depositor = makeAddr("depositor");

        token = new OPCToken();

        // Deploy FundIsolation via proxy
        FundIsolation impl = new FundIsolation();
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(impl),
            abi.encodeCall(FundIsolation.initialize, (address(token), address(this), 48 hours))
        );
        fundIsolation = FundIsolation(address(proxy));

        // Distribute tokens
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = depositor;
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);

        // Register pools
        poolA = keccak256("PoolA");
        poolB = keccak256("PoolB");
        poolC = keccak256("PoolC");
        fundIsolation.registerPool(poolA, "PoolA", managerA);
        fundIsolation.registerPool(poolB, "PoolB", managerB);
        fundIsolation.registerPool(poolC, "PoolC", managerC);

        allPoolIds = new bytes32[](3);
        allPoolIds[0] = poolA;
        allPoolIds[1] = poolB;
        allPoolIds[2] = poolC;

        // Initial deposit
        vm.startPrank(depositor);
        token.approve(address(fundIsolation), 100_000_000 * 1e18);
        fundIsolation.deposit(poolA, 30_000_000 * 1e18);
        fundIsolation.deposit(poolB, 40_000_000 * 1e18);
        fundIsolation.deposit(poolC, 30_000_000 * 1e18);
        vm.stopPrank();

        handler = new FundIsolationHandler(token, fundIsolation, allPoolIds, depositor);
        targetContract(address(handler));
    }

    /// @notice Sum of all pool balances must always ≤ contract's actual token balance
    function invariant_poolBalancesSumLteContractBalance() public view {
        uint256 poolSum = fundIsolation.getPoolBalance(poolA)
            + fundIsolation.getPoolBalance(poolB)
            + fundIsolation.getPoolBalance(poolC);
        uint256 contractBalance = token.balanceOf(address(fundIsolation));
        assertLe(poolSum, contractBalance);
    }

    /// @notice Sum of all pool balances must always == contract's actual token balance
    ///         (stronger: with no external transfers, should be exact equality)
    function invariant_poolBalancesSumEqContractBalance() public view {
        uint256 poolSum = fundIsolation.getPoolBalance(poolA)
            + fundIsolation.getPoolBalance(poolB)
            + fundIsolation.getPoolBalance(poolC);
        uint256 contractBalance = token.balanceOf(address(fundIsolation));
        assertEq(poolSum, contractBalance);
    }
}
