// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.15;

import {Test} from "forge-std/Test.sol";
import {CometExtInterface} from "comet/CometExtInterface.sol";
import {CometStorage} from "comet/CometStorage.sol";
import {IERC20NonStandard} from "comet/interfaces/IERC20NonStandard.sol";
import {ProxyAdmin} from "comet/vendor/proxy/transparent/ProxyAdmin.sol";
import {TransparentUpgradeableProxy} from "comet/vendor/proxy/transparent/TransparentUpgradeableProxy.sol";
import {LithiumMarketService as Market} from "../src/service/LithiumMarketService.sol";
import {LithiumNativeService} from "../src/service/LithiumNativeService.sol";

/// @dev Read-only RPC fork. No broadcast path or signing material.
contract ServiceForkTest is Test {
    bytes32 constant IMPLEMENTATION = bytes32(uint256(keccak256("eip1967.proxy.implementation")) - 1);
    bytes32 constant ADMIN = bytes32(uint256(keccak256("eip1967.proxy.admin")) - 1);

    struct Sums {
        uint256 supplied;
        uint256 borrowed;
        uint256 collateral;
        uint256 active;
        bytes32 digest;
    }

    function testForkUSDC() external {
        check(0, false);
    }

    function testForkUSDT() external {
        check(1, false);
    }

    function testForkNative() external {
        check(2, false);
    }

    function testForkBridgedUSDC() external {
        check(3, false);
    }

    // Keep source accounting checks separate from the before/after comparison.
    // A pre-existing discrepancy must remain visible even if an upgrade preserves it.
    function testSourceUSDC() external {
        check(0, true);
    }

    function testSourceUSDT() external {
        check(1, true);
    }

    function testSourceNative() external {
        check(2, true);
    }

    function testSourceBridgedUSDC() external {
        check(3, true);
    }

    function check(uint256 index, bool checkSource) internal {
        if (!vm.envOr("LITHIUM_SERVICE_FORK", false)) {
            vm.skip(true);
            return;
        }
        string memory data = vm.readFile("cache/service-fork.json");
        uint256 height = vm.parseJsonUint(data, ".block");
        vm.createSelectFork(vm.envOr("LITEFORGE_RPC_URL", string("litvm_liteforge")), height);
        vm.setEvmVersion("prague");
        assertEq(block.chainid, 4441);
        assertEq(block.number, height);
        string memory p = string.concat(".markets[", vm.toString(index), "].");
        Market m = Market(payable(vm.parseJsonAddress(data, string.concat(p, "proxy"))));
        address[] memory accounts = vm.parseJsonAddressArray(data, string.concat(p, "accounts"));
        address previous = vm.parseJsonAddress(data, string.concat(p, "implementation"));
        address admin = vm.parseJsonAddress(data, string.concat(p, "admin"));
        address owner = vm.parseJsonAddress(data, string.concat(p, "owner"));
        assertEq(previous.codehash, vm.parseJsonBytes32(data, string.concat(p, "runtime")));
        assertEq(address(uint160(uint256(vm.load(address(m), IMPLEMENTATION)))), previous);
        assertEq(address(uint160(uint256(vm.load(address(m), ADMIN)))), admin);
        assertEq(ProxyAdmin(admin).owner(), owner);
        assertEq(m.baseToken(), vm.parseJsonAddress(data, string.concat(p, "base")));
        assertEq(vm.load(address(m), bytes32(uint256(index == 2 ? 10 : 9))), bytes32(0));
        if (checkSource) {
            Sums memory sums = positionsOf(m, accounts);
            CometStorage.TotalsBasic memory totals = CometExtInterface(address(m)).totalsBasic();
            (uint128 totalCollateral,) = m.totalsCollateral(m.getAssetInfo(0).asset);
            assertEq(sums.borrowed, totals.totalBorrowBase, "incomplete borrowed principal");
            assertEq(sums.collateral, totalCollateral, "incomplete collateral");
            assertEq(sums.supplied, totals.totalSupplyBase, "supplied principal differs from aggregate");
            return;
        }

        address next = deployCode(
            index == 2
                ? "LithiumNativeService.sol:LithiumNativeService"
                : "LithiumStableService.sol:LithiumStableService",
            vm.parseJsonBytes(data, string.concat(p, "args"))
        );
        assertLe(next.code.length, 24576);
        bytes32 original = state(m);
        Sums memory positions = positionsOf(m, accounts);
        vm.record();
        vm.prank(owner);
        ProxyAdmin(admin).upgrade(TransparentUpgradeableProxy(payable(address(m))), next);
        (, bytes32[] memory writes) = vm.accesses(address(m));
        assertEq(writes.length, 1);
        assertEq(writes[0], IMPLEMENTATION);
        assertEq(address(uint160(uint256(vm.load(address(m), IMPLEMENTATION)))), next);
        assertEq(state(m), original, "market configuration or balances changed");
        Sums memory afterUpgrade = positionsOf(m, accounts);
        assertEq(afterUpgrade.digest, positions.digest, "position changed");
        assertEq(afterUpgrade.active, positions.active);
        assertEq(afterUpgrade.supplied, positions.supplied);
        assertEq(afterUpgrade.borrowed, positions.borrowed);
        assertEq(afterUpgrade.collateral, positions.collateral);
        assertFalse(m.isCollateralDeactivated());
        vm.expectRevert(abi.encodeWithSignature("AlreadyInitialized()"));
        m.initializeStorage();
        emit log_named_uint("Block", height);
        emit log_named_uint("Addresses", accounts.length);
        emit log_named_bytes32("Position digest", positions.digest);
    }

    function state(Market m) internal view returns (bytes32) {
        address asset = m.getAssetInfo(0).asset;
        address token = m.baseToken() == address(0) ? asset : m.baseToken();
        bytes32 h = keccak256(
            abi.encode(
                m.governor(),
                m.pauseGuardian(),
                m.extensionDelegate(),
                m.baseToken(),
                m.baseTokenPriceFeed(),
                m.getAssetInfo(0),
                m.numAssets(),
                m.decimals(),
                m.baseScale()
            )
        );
        h = keccak256(
            abi.encode(
                h,
                m.supplyKink(),
                m.supplyPerSecondInterestRateSlopeLow(),
                m.supplyPerSecondInterestRateSlopeHigh(),
                m.supplyPerSecondInterestRateBase(),
                m.borrowKink(),
                m.borrowPerSecondInterestRateSlopeLow(),
                m.borrowPerSecondInterestRateSlopeHigh(),
                m.borrowPerSecondInterestRateBase()
            )
        );
        h = keccak256(
            abi.encode(
                h,
                m.storeFrontPriceFactor(),
                m.trackingIndexScale(),
                m.baseTrackingSupplySpeed(),
                m.baseTrackingBorrowSpeed(),
                m.baseMinForRewards(),
                m.baseBorrowMin(),
                m.targetReserves()
            )
        );
        h = keccak256(
            abi.encode(
                h,
                CometExtInterface(address(m)).totalsBasic(),
                m.totalSupply(),
                m.totalBorrow(),
                m.getReserves(),
                m.getCollateralReserves(asset),
                m.getUtilization(),
                m.accountedNative(),
                address(m).balance,
                IERC20NonStandard(token).balanceOf(address(m))
            )
        );
        if (m.baseToken() == address(0)) {
            h = keccak256(abi.encode(h, LithiumNativeService(payable(address(m))).accountedCollateral()));
        }
        return h;
    }

    function positionsOf(Market m, address[] memory accounts) internal returns (Sums memory sums) {
        CometExtInterface ext = CometExtInterface(address(m));
        address asset = m.getAssetInfo(0).asset;
        for (uint256 i; i < accounts.length; ++i) {
            address account = accounts[i];
            if (i > 0) require(account > accounts[i - 1], "duplicate or unsorted account");
            (int104 principal, uint64 tracking, uint64 accrued, uint16 assets, uint8 reserved) = m.userBasic(account);
            uint128 collateral = ext.collateralBalanceOf(account, asset);
            if (principal > 0) sums.supplied += uint104(principal);
            if (principal < 0) sums.borrowed += uint256(-int256(principal));
            sums.collateral += collateral;
            if (principal != 0 || collateral != 0) ++sums.active;
            sums.digest = keccak256(
                abi.encode(
                    sums.digest,
                    account,
                    principal,
                    tracking,
                    accrued,
                    assets,
                    reserved,
                    collateral,
                    m.balanceOf(account),
                    m.borrowBalanceOf(account)
                )
            );
        }
        emit log_named_uint("Active positions", sums.active);
    }
}
