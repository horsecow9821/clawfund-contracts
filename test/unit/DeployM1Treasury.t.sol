// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployM1} from "../../script/deploy/DeployM1.s.sol";
import {Treasury} from "../../src/treasury/Treasury.sol";

/// @notice Red-team S5-F3 (C10) regression: post-deploy Treasury must have a
///         resilient 2-of-3 signer set, not the previous 2-of-2 dead-man switch.
contract DeployM1TreasuryTest is Test {
    DeployM1 script;

    // Known private key / address pair (Anvil default #0)
    uint256 constant DEPLOYER_PK =
        0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    address constant DEPLOYER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;

    address constant FOUNDER_COLD = 0x1111111111111111111111111111111111111111;
    address constant FOUNDER_HOT = 0x2222222222222222222222222222222222222222;
    address constant MULTISIG = 0x3333333333333333333333333333333333333333;

    function setUp() public {
        vm.setEnv("DEPLOYER_PRIVATE_KEY", vm.toString(DEPLOYER_PK));
        vm.setEnv("FOUNDER_COLD_WALLET", vm.toString(FOUNDER_COLD));
        vm.setEnv("FOUNDER_HOT_WALLET", vm.toString(FOUNDER_HOT));
        vm.setEnv("MULTISIG_ADDRESS", vm.toString(MULTISIG));
        script = new DeployM1();
    }

    /// @notice After the full DeployM1.run(), Treasury must have exactly 3
    ///         signers (multisig, founderColdWallet, founderHotWallet) with
    ///         threshold=2 and the deployer must be REMOVED.
    function test_deployM1_endState_treasury3SignersNoDeployer() public {
        script.run();

        Treasury treasury = script.treasury();

        // Deployer must not be a signer.
        assertFalse(treasury.isSigner(DEPLOYER), "deployer still a signer");

        // Exactly 3 remaining signers.
        assertEq(treasury.signerCount(), 3, "expected 3 signers post-deploy");

        // Threshold unchanged (2) — losing any 1 key does not brick the Treasury.
        assertEq(treasury.threshold(), 2, "threshold should be 2 of 3");

        // All 3 expected signers present.
        assertTrue(treasury.isSigner(MULTISIG), "multisig missing");
        assertTrue(treasury.isSigner(FOUNDER_COLD), "founder cold missing");
        assertTrue(treasury.isSigner(FOUNDER_HOT), "founder hot missing");
    }
}
