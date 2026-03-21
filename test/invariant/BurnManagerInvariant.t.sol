// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {BurnManager} from "../../src/burn/BurnManager.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

/// @title BurnManager Invariant: burn rate monotonically decreases as circulating supply drops
contract BurnManagerHandler is Test {
    OPCToken public token;
    BurnManager public burnManager;
    address public user;

    uint256 public lastBurnRate;
    uint256 public lastCirculating;

    constructor(OPCToken _token, BurnManager _bm, address _user) {
        token = _token;
        burnManager = _bm;
        user = _user;
        lastBurnRate = _bm.getCurrentBurnRate();
        lastCirculating = token.circulatingSupply();
    }

    function burnTokens(uint256 amount) external {
        uint256 balance = token.balanceOf(user);
        if (balance == 0) return;
        amount = bound(amount, 1, balance);

        vm.prank(user);
        token.burn(amount);

        uint256 newCirculating = token.circulatingSupply();
        uint256 newRate = burnManager.getCurrentBurnRate();

        // If circulating decreased, rate should be <= previous rate (monotonically non-increasing)
        if (newCirculating < lastCirculating) {
            assertLe(newRate, lastBurnRate, "Burn rate increased as supply decreased");
        }

        lastBurnRate = newRate;
        lastCirculating = newCirculating;
    }

    function burnFee(uint256 amount) external {
        uint256 balance = token.balanceOf(user);
        if (balance < 1e18) return;
        amount = bound(amount, 1e18, balance);

        vm.prank(user);
        token.approve(address(burnManager), amount);

        burnManager.burnFee(user, amount);

        uint256 newRate = burnManager.getCurrentBurnRate();
        uint256 newCirculating = token.circulatingSupply();

        if (newCirculating < lastCirculating) {
            assertLe(newRate, lastBurnRate, "Burn rate increased as supply decreased");
        }

        lastBurnRate = newRate;
        lastCirculating = newCirculating;
    }
}

contract BurnManagerInvariantTest is Test {
    OPCToken public token;
    BurnManager public burnManager;
    BurnManagerHandler public handler;
    address public user;

    function setUp() public {
        user = makeAddr("user");

        token = new OPCToken();

        // Deploy BurnManager via proxy
        BurnManager impl = new BurnManager();
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(impl),
            abi.encodeCall(BurnManager.initialize, (address(token)))
        );
        burnManager = BurnManager(address(proxy));

        token.setBurnManager(address(burnManager));

        // Distribute all tokens to user
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = user;
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);

        handler = new BurnManagerHandler(token, burnManager, user);
        targetContract(address(handler));
    }

    /// @notice Burn rate must always be >= MIN_BURN_RATE
    function invariant_burnRateAboveMinimum() public view {
        uint256 rate = burnManager.getCurrentBurnRate();
        assertGe(rate, Constants.MIN_BURN_RATE);
    }

    /// @notice totalBurned in BurnManager <= totalBurned in OPCToken
    function invariant_burnManagerTotalBurnedLteToken() public view {
        assertLe(burnManager.totalBurned(), token.totalBurned());
    }
}
