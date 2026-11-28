// SPDX-License-Identifier: LicenseRef-Lithium-Proprietary
pragma solidity 0.8.30;

import {Script} from "forge-std/Script.sol";
import {LiteForgeTokenDispenser} from "../src/testnet/LiteForgeTokenDispenser.sol";

contract DeployLiteForgeTokenDispenser is Script {
    address private constant USDC = 0xc4361F046d767615ea70b8C65f7740CEB775Bbed;
    address private constant USDT = 0xb341d9bce2C1Cee5ed2cD8B26d0F9EB420272A39;

    function run() external returns (LiteForgeTokenDispenser dispenser) {
        vm.startBroadcast();
        dispenser = new LiteForgeTokenDispenser(USDC, USDT);
        vm.stopBroadcast();
    }
}
