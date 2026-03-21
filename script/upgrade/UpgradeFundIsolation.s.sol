// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";

/// @title UpgradeFundIsolation - Upgrade FundIsolation proxy to v2
/// @notice Deploys a new FundIsolation implementation and upgrades the existing UUPS proxy
contract UpgradeFundIsolation is Script {
    function run(address fundIsolationProxy) external {
        uint256 deployerKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        vm.startBroadcast(deployerKey);

        // Deploy new implementation
        FundIsolation newImpl = new FundIsolation();
        console.log("FundIsolation new impl:", address(newImpl));

        // Upgrade proxy (no re-init needed for v2 — only additive setGovernance)
        UUPSUpgradeable(fundIsolationProxy).upgradeToAndCall(
            address(newImpl),
            ""
        );

        console.log("FundIsolation upgraded to v2:", address(newImpl));
        console.log("FundIsolation proxy:         ", fundIsolationProxy);

        vm.stopBroadcast();
    }
}
