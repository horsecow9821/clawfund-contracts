// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {Constants} from "../../src/libraries/Constants.sol";

/// @title OPCToken Invariant: totalSupply() + totalBurned == 1B (always)
contract OPCTokenHandler is Test {
    OPCToken public token;
    address[] public actors;

    constructor(OPCToken _token) {
        token = _token;
        actors.push(makeAddr("actor0"));
        actors.push(makeAddr("actor1"));
        actors.push(makeAddr("actor2"));
    }

    function transfer(uint256 actorSeed, uint256 toSeed, uint256 amount) external {
        address from = actors[actorSeed % actors.length];
        address to = actors[toSeed % actors.length];
        if (from == to) return;

        uint256 balance = token.balanceOf(from);
        if (balance == 0) return;
        amount = bound(amount, 1, balance);

        vm.prank(from);
        token.transfer(to, amount);
    }

    function burn(uint256 actorSeed, uint256 amount) external {
        address actor = actors[actorSeed % actors.length];
        uint256 balance = token.balanceOf(actor);
        if (balance == 0) return;
        amount = bound(amount, 1, balance);

        vm.prank(actor);
        token.burn(amount);
    }
}

contract OPCTokenInvariantTest is Test {
    OPCToken public token;
    OPCTokenHandler public handler;

    function setUp() public {
        token = new OPCToken();

        handler = new OPCTokenHandler(token);

        // Distribute tokens to handler actors
        address[] memory recipients = new address[](3);
        uint256[] memory amounts = new uint256[](3);
        recipients[0] = makeAddr("actor0");
        amounts[0] = 400_000_000 * 1e18;
        recipients[1] = makeAddr("actor1");
        amounts[1] = 300_000_000 * 1e18;
        recipients[2] = makeAddr("actor2");
        amounts[2] = 300_000_000 * 1e18;
        token.distributeTo(recipients, amounts);

        targetContract(address(handler));
    }

    /// @notice totalSupply (ERC20 tracked) == TOTAL_SUPPLY always, since burns go to dead address
    function invariant_totalSupplyConstant() public view {
        assertEq(token.totalSupply(), Constants.TOTAL_SUPPLY);
    }

    /// @notice circulatingSupply + totalBurned == TOTAL_SUPPLY always
    function invariant_circulatingPlusBurnedEqualsTotal() public view {
        uint256 circulating = token.circulatingSupply();
        uint256 burned = token.totalBurned();
        assertEq(circulating + burned, Constants.TOTAL_SUPPLY);
    }

    /// @notice Dead address balance == totalBurned
    function invariant_deadAddressBalanceEqualsTotalBurned() public view {
        uint256 deadBalance = token.balanceOf(Constants.BURN_ADDRESS);
        assertEq(deadBalance, token.totalBurned());
    }
}
