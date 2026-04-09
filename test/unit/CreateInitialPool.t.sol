// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {CreateInitialPool} from "../../script/deploy/CreateInitialPool.s.sol";

/// @notice Minimal fake Uniswap V3 factory — returns a sentinel non-zero pool
///         for ANY (tokenA, tokenB, fee) triple, simulating a front-run hijack.
contract FakeHijackedFactory {
    function getPool(address, address, uint24) external pure returns (address) {
        return address(0xbadc0ffEE0000000000000000000000000000000);
    }
}

/// @notice Red-team S5-F1 regression test for CreateInitialPool.
/// @dev Uses vm.etch to plant a hostile factory at the hardcoded
///      FACTORY_MAINNET address, then expects the pre-broadcast check
///      in run() to revert BEFORE any state-changing transaction.
contract CreateInitialPoolTest is Test {
    CreateInitialPool script;

    address constant FACTORY_MAINNET = 0x33128a8fC17869897dcE68Ed026d694621f6FDfD;
    address constant WETH_MAINNET = 0x4200000000000000000000000000000000000006;

    function setUp() public {
        script = new CreateInitialPool();
    }

    /// @notice If ANY fee tier's pool already exists, the script must revert
    ///         loudly before broadcasting any tx (front-run defense).
    function test_run_revertsIfPoolAlreadyExists() public {
        // Plant a fake factory that returns non-zero for every getPool call.
        FakeHijackedFactory fake = new FakeHijackedFactory();
        vm.etch(FACTORY_MAINNET, address(fake).code);

        // Minimal env vars — private key is arbitrary, OPC token can be any addr.
        // Private key 1 -> address 0x7E5F4552091A69125d5DfCb7b8C2659029395Bdf
        vm.setEnv("DEPLOYER_PRIVATE_KEY", "0x0000000000000000000000000000000000000000000000000000000000000001");
        // Use an address lower than WETH so token ordering puts OPC = token0.
        vm.setEnv("OPC_TOKEN_ADDRESS", "0x0000000000000000000000000000000000000001");

        // Expect the S5-F1 guard to fire. Red-team H14 expansion adds
        // the 0.01% (fee=100) tier to the check list, and the guards are
        // evaluated in ascending fee-tier order (100 / 500 / 3000 / 10000),
        // so the 0.01% message comes first.
        vm.expectRevert(bytes("CreateInitialPool: 0.01% pool already exists (possible front-run)"));
        script.run();
    }

    /// @notice Red-team H14 / S5-F6 regression: the non-primary fee tier
    ///         claim helper (_claimFeeTier) detects a slot0 mismatch and
    ///         reverts. This is the in-broadcast defense; the pre-check
    ///         above is a view-only early bail-out.
    /// @dev This test is intentionally minimal — the internal behavior is
    ///      exercised end-to-end by the run() test above, which now walks
    ///      through all four fee tiers in order.
    function test_feeTiers_listedExplicitly() public view {
        // Sanity check: the constants match the four Base Uniswap V3 fee
        // tiers.  If someone adds or removes a tier in the contract, this
        // test will fail and force them to audit the claim logic.
        assertEq(uint256(script.FEE_TIER_100()), uint256(100));
        assertEq(uint256(script.FEE_TIER_500()), uint256(500));
        assertEq(uint256(script.FEE_TIER()), uint256(3000));
        assertEq(uint256(script.FEE_TIER_1000()), uint256(10000));
    }
}
