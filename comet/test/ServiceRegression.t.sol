// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.15;

import {LithiumCometTest} from "./LithiumComet.t.sol";
import {LithiumUSDTCometTest} from "./LithiumUSDTComet.t.sol";
import {LithiumNativeBaseCometTest} from "./LithiumNativeBaseComet.t.sol";
import {LithiumCometInvariantTest} from "./LithiumCometInvariant.t.sol";
import {LithiumNativeBaseInvariantTest} from "./LithiumNativeBaseInvariant.t.sol";
import {CometConfiguration} from "comet/CometConfiguration.sol";
import {TransparentUpgradeableProxy} from "comet/vendor/proxy/transparent/TransparentUpgradeableProxy.sol";

// Exercise the original regression suites through upgraded proxies, with the original fixture balances.
contract ServiceStableRegressionTest is LithiumCometTest {
    function setUp() public override {
        super.setUp();
        address next = deployCode("LithiumStableService.sol:LithiumStableService", abi.encode(config));
        vm.prank(proxyAdmin);
        TransparentUpgradeableProxy(payable(address(comet))).upgradeTo(next);
    }

    function testBaseSupplyEarnsInterest() public override {
        // This fixture uses a nonzero supply intercept. An idle market must fund it from reserves.
        usdc.mint(address(comet), 3000e6);
        super.testBaseSupplyEarnsInterest();
    }
}

contract ServiceUSDTRegressionTest is LithiumUSDTCometTest {
    function setUp() public override {
        super.setUp();
        CometConfiguration.Configuration memory c = config;
        c.baseToken = address(usdt);
        c.baseTokenPriceFeed = config.assetConfigs[0].priceFeed;
        c.baseMinForRewards = 1e6;
        c.baseBorrowMin = 1e6;
        c.targetReserves = 100e6;
        c.extensionDelegate = usdtMarket.extensionDelegate();
        c.assetConfigs[0] =
            CometConfiguration.AssetConfig(address(0), config.baseTokenPriceFeed, 18, 6e17, 7e17, 9e17, 1000 ether);
        address next = deployCode("LithiumStableService.sol:LithiumStableService", abi.encode(c));
        vm.prank(proxyAdmin);
        TransparentUpgradeableProxy(payable(address(usdtMarket))).upgradeTo(next);
    }
}

contract ServiceNativeRegressionTest is LithiumNativeBaseCometTest {
    function setUp() public override {
        super.setUp();
        address next = deployCode("LithiumNativeService.sol:LithiumNativeService", abi.encode(config));
        vm.prank(proxyAdmin);
        TransparentUpgradeableProxy(payable(address(market))).upgradeTo(next);
    }
}

contract ServiceStableInvariantTest is LithiumCometInvariantTest {
    function setUp() public override {
        super.setUp();
        address next = deployCode("LithiumStableService.sol:LithiumStableService", abi.encode(config));
        vm.prank(proxyAdmin);
        TransparentUpgradeableProxy(payable(address(comet))).upgradeTo(next);
    }
}

contract ServiceNativeInvariantTest is LithiumNativeBaseInvariantTest {
    function setUp() public override {
        super.setUp();
        address next = deployCode("LithiumNativeService.sol:LithiumNativeService", abi.encode(config));
        vm.prank(proxyAdmin);
        TransparentUpgradeableProxy(payable(address(market))).upgradeTo(next);
    }
}
