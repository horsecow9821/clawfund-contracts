// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {Governance} from "../../src/governance/Governance.sol";
import {IdentityGateway} from "../../src/governance/IdentityGateway.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";

/// @title DeployM2 - Deploy M2 Governance module (two-phase: Deployer Phase 1 + Multisig Phase 2)
/// @notice Phase 1 (this script): broadcasts from Deployer. Deploys Governance proxy,
///         IdentityGateway, and FundIsolation v2 impl. Does NOT upgrade or configure
///         M1 contracts (those require multisig/Ledger).
///         Phase 2 transactions must be signed by the multisig owner via Ledger.
/// @dev Red-team S5-F2 fix: the old single-phase DeployM2.s.sol (which broadcast from
///      Deployer but called onlyOwner=multisig functions and was completely unrunnable)
///      has been DELETED. This file is DeployM2Phase1 renamed to DeployM2.s.sol; the
///      two-phase split is now the only path.
contract DeployM2 is Script {
    function run() external {
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        address fundIsolationProxy = vm.envAddress("FUND_ISOLATION_PROXY");
        address airdropVestingProxy = vm.envAddress("AIRDROP_VESTING_PROXY");
        address burnManagerProxy = vm.envAddress("BURN_MANAGER_PROXY");
        address treasuryProxy = vm.envAddress("TREASURY_PROXY");
        // Red-team S4-F2 fix: Governance no longer takes a trusted forwarder.
        address verifierHotWallet = vm.envAddress("VERIFIER_HOT_WALLET");
        address multisig = vm.envAddress("MULTISIG_ADDRESS");

        console.log("=== DeployM2 Phase 1: Deploy New Contracts ===");
        console.log("Deployer:", deployer);
        console.log("Multisig (owner):", multisig);

        vm.startBroadcast(deployerKey);

        // 1. Deploy new FundIsolation implementation (for later upgrade by multisig)
        FundIsolation fundIsolationV2 = new FundIsolation();
        console.log("FundIsolation v2 impl:", address(fundIsolationV2));

        // 2. Deploy Governance implementation + proxy (no trusted forwarder param after C7 fix).
        //    Red-team H15 / S5-F7: BurnManager + Treasury added to initial whitelist so
        //    governance proposals can target them without requiring a follow-up
        //    addProposalTarget proposal.
        Governance govImpl = new Governance();
        console.log("Governance impl:", address(govImpl));

        bytes memory initData = abi.encodeCall(
            Governance.initialize,
            (multisig, airdropVestingProxy, fundIsolationProxy, multisig, burnManagerProxy, treasuryProxy)
        );
        ERC1967Proxy govProxy = new ERC1967Proxy(address(govImpl), initData);
        Governance governance = Governance(address(govProxy));
        console.log("Governance proxy:", address(govProxy));

        // 3. Deploy IdentityGateway (immutable)
        IdentityGateway gateway = new IdentityGateway(address(governance), verifierHotWallet, multisig);
        console.log("IdentityGateway:", address(gateway));

        // 4. Configure Governance — set IdentityGateway
        //    (Governance owner is multisig, but deployer is owner during this tx
        //     because initialize sets owner to multisig... wait, let me check)
        //    Actually, Governance.initialize sets owner to multisig, so only multisig can call this.
        //    This must go to Phase 2.

        vm.stopBroadcast();

        // Log Phase 2 instructions
        console.log("");
        console.log("=== Phase 1 Complete ===");
        console.log("=== Phase 2: Multisig (Ledger) must execute these transactions ===");
        console.log("");
        console.log("TX 0: FundIsolation.scheduleUpgrade(newImpl)  [MUST DO FIRST - 72h timelock]");
        console.log("  To:", fundIsolationProxy);
        console.log("  NewImpl:", address(fundIsolationV2));
        console.log("  [wait 72 hours before TX 1]");
        console.log("");
        console.log("TX 1: FundIsolation.upgradeToAndCall(newImpl, '')  [only after 72h elapsed]");
        console.log("  To:", fundIsolationProxy);
        console.log("  NewImpl:", address(fundIsolationV2));
        console.log("");
        console.log("TX 2: Governance.initIdentityGateway(gateway) [first-time, instant]");
        console.log("  To:", address(govProxy));
        console.log("  Gateway:", address(gateway));
        console.log("");
        console.log("TX 3: AirdropVesting.scheduleVoteOracleChange(governance) [48h delay]");
        console.log("  To:", airdropVestingProxy);
        console.log("  Governance:", address(govProxy));
        console.log("  NOTE: DeployM1 set voteOracle=multisig as placeholder via initVoteOracle().");
        console.log("  Since initVoteOracle is one-time, use scheduleVoteOracleChange + wait 48h");
        console.log("  + executeVoteOracleChange to rotate to Governance.");
        console.log("");
        console.log("TX 3b: AirdropVesting.executeVoteOracleChange() [after 48h]");
        console.log("  To:", airdropVestingProxy);
        console.log("");
        console.log("TX 4: BurnManager.setGovernance(governance)");
        console.log("  To:", vm.envAddress("BURN_MANAGER_PROXY"));
        console.log("  Governance:", address(govProxy));
        console.log("");
        console.log("TX 5: FundIsolation.setGovernance(governance)");
        console.log("  To:", fundIsolationProxy);
        console.log("  Governance:", address(govProxy));
    }
}
