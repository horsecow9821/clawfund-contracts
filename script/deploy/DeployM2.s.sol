// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";

import {Governance} from "../../src/governance/Governance.sol";
import {IdentityGateway} from "../../src/governance/IdentityGateway.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {AirdropVesting} from "../../src/vesting/AirdropVesting.sol";
import {BurnManager} from "../../src/burn/BurnManager.sol";

/// @title DeployM2 - M2 Governance Module Deployment Script
/// @notice Upgrades FundIsolation to v2, deploys Governance (UUPS proxy) and
///         IdentityGateway (immutable), then wires all M1/M2 cross-contract links.
contract DeployM2 is Script {
    // ============ Deployment State ============

    Governance public governance;
    IdentityGateway public identityGateway;

    // ============ Run ============

    function run() external {
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        // M1 proxy addresses (from previous deployment)
        address fundIsolationProxy = vm.envAddress("FUND_ISOLATION_PROXY");
        address airdropVestingProxy = vm.envAddress("AIRDROP_VESTING_PROXY");
        address burnManagerProxy = vm.envAddress("BURN_MANAGER_PROXY");

        // ERC-2771 trusted forwarder (Coinbase Paymaster / Gelato)
        address trustedForwarder = vm.envAddress("TRUSTED_FORWARDER");

        // Identity verification hot wallet (backend signer)
        address verifierHotWallet = vm.envAddress("VERIFIER_HOT_WALLET");

        // Maintainer multisig (emergency pause, governance owner)
        address multisig = vm.envAddress("MULTISIG_ADDRESS");

        console.log("=== DeployM2 Starting ===");
        console.log("Deployer:             ", deployer);
        console.log("FundIsolation proxy:  ", fundIsolationProxy);
        console.log("AirdropVesting proxy: ", airdropVestingProxy);
        console.log("BurnManager proxy:    ", burnManagerProxy);
        console.log("TrustedForwarder:     ", trustedForwarder);
        console.log("VerifierHotWallet:    ", verifierHotWallet);
        console.log("Multisig:             ", multisig);

        vm.startBroadcast(deployerKey);

        // Step 1: Upgrade FundIsolation to v2 (adds setGovernance support)
        _upgradeFundIsolation(fundIsolationProxy);

        // Step 2: Deploy Governance (UUPS proxy)
        _deployGovernance(trustedForwarder, multisig, airdropVestingProxy, fundIsolationProxy, multisig);

        // Step 3: Deploy IdentityGateway (immutable)
        _deployIdentityGateway(verifierHotWallet, multisig);

        // Step 4: Configure Governance — wire IdentityGateway
        governance.setIdentityGateway(address(identityGateway));
        console.log("Governance: IdentityGateway set");

        // Step 5: Wire M1 contracts to new Governance
        AirdropVesting(airdropVestingProxy).setVoteOracle(address(governance));
        console.log("AirdropVesting: VoteOracle updated to Governance");

        BurnManager(burnManagerProxy).setGovernance(address(governance));
        console.log("BurnManager: Governance set");

        FundIsolation(fundIsolationProxy).setGovernance(address(governance));
        console.log("FundIsolation: Governance set");

        vm.stopBroadcast();

        _logSummary();
    }

    // ============ Internal Deployment Helpers ============

    function _upgradeFundIsolation(address fundIsolationProxy) internal {
        FundIsolation newImpl = new FundIsolation();
        UUPSUpgradeable(fundIsolationProxy).upgradeToAndCall(address(newImpl), "");
        console.log("FundIsolation new impl:", address(newImpl));
        console.log("FundIsolation upgraded to v2 (proxy unchanged):", fundIsolationProxy);
    }

    function _deployGovernance(
        address trustedForwarder,
        address owner,
        address airdropVesting,
        address fundIsolation,
        address maintainerMultisig
    ) internal {
        // Deploy implementation (constructor sets trustedForwarder immutable + disables initializers)
        Governance govImpl = new Governance(trustedForwarder);
        console.log("Governance (impl):    ", address(govImpl));

        // Encode initialize call
        bytes memory initData = abi.encodeCall(
            Governance.initialize,
            (owner, airdropVesting, fundIsolation, maintainerMultisig)
        );

        // Deploy ERC1967 proxy
        ERC1967Proxy proxy = new ERC1967Proxy(address(govImpl), initData);
        governance = Governance(address(proxy));
        console.log("Governance (proxy):   ", address(proxy));
    }

    function _deployIdentityGateway(address verifier, address owner) internal {
        identityGateway = new IdentityGateway(address(governance), verifier, owner);
        console.log("IdentityGateway:      ", address(identityGateway));
    }

    // ============ Summary ============

    function _logSummary() internal view {
        console.log("");
        console.log("=== DeployM2 Complete ===");
        console.log("Governance (proxy):   ", address(governance));
        console.log("IdentityGateway:      ", address(identityGateway));
    }
}
