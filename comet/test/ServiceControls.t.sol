// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.15;

import {LithiumCometFixture} from "./LithiumComet.t.sol";
import {NativeBaseFixture} from "./LithiumNativeBaseComet.t.sol";
import {LithiumMarketService as Service} from "../src/service/LithiumMarketService.sol";
import {CometMainInterface} from "comet/CometMainInterface.sol";
import {TransparentUpgradeableProxy} from "comet/vendor/proxy/transparent/TransparentUpgradeableProxy.sol";

contract ServiceControlsTest is LithiumCometFixture {
    Service internal service;

    function setUp() public override {
        super.setUp();
        address next = deployCode("LithiumStableService.sol:LithiumStableService", abi.encode(config));
        vm.prank(proxyAdmin);
        TransparentUpgradeableProxy(payable(address(comet))).upgradeTo(next);
        service = Service(payable(address(comet)));
    }

    function testFuzzIndividualRestrictions(uint8 raw) external {
        Service.Action action = Service.Action(bound(raw, 0, 7));
        deposit(alice, 10 ether);
        vm.expectRevert(CometMainInterface.Unauthorized.selector);
        vm.prank(alice);
        service.setActionPaused(action, true);
        vm.prank(guardian);
        service.setActionPaused(action, true);
        for (uint8 i; i < 8; ++i) {
            assertEq(service.isActionPaused(Service.Action(i)), i == uint8(action));
        }
        vm.expectRevert(abi.encodeWithSelector(Service.ActionPaused.selector, action));
        execute(action);
        service.setActionPaused(action, false);
        execute(action);
        assertEq(comet.accountedNative(), address(comet).balance);
    }

    function execute(Service.Action action) internal {
        if (action == Service.Action.BaseSupply) comet.supply(address(usdc), 10e6);
        if (action == Service.Action.CollateralSupply) deposit(alice, 1 ether);
        if (action == Service.Action.LenderWithdrawal) comet.withdraw(address(usdc), 10e6);
        if (action == Service.Action.Borrow) borrow(10e6);
        if (action == Service.Action.CollateralWithdrawal) {
            vm.prank(alice);
            comet.withdraw(address(0), 1 ether);
        }
        if (action == Service.Action.LenderTransfer) comet.transfer(bob, 10e6);
        if (action == Service.Action.BorrowTransfer) {
            vm.prank(alice);
            comet.transfer(bob, 10e6);
        }
        if (action == Service.Action.CollateralTransfer) {
            vm.prank(alice);
            comet.transferAsset(bob, address(0), 1 ether);
        }
    }

    function testBorrowPauseAllowsLiquidityExitAndRepayment() external {
        deposit(alice, 5 ether);
        borrow(50e6);
        service.setActionPaused(Service.Action.Borrow, true);
        service.setActionPaused(Service.Action.BorrowTransfer, true);
        vm.prank(alice);
        ext.allow(bob, true);
        vm.expectRevert(abi.encodeWithSelector(Service.ActionPaused.selector, Service.Action.Borrow));
        vm.prank(bob);
        comet.withdrawFrom(alice, bob, address(usdc), 10e6);
        vm.expectRevert(abi.encodeWithSelector(Service.ActionPaused.selector, Service.Action.BorrowTransfer));
        vm.prank(bob);
        comet.transferFrom(alice, bob, 10e6);
        comet.withdraw(address(usdc), 10e6);
        vm.prank(alice);
        comet.supply(address(usdc), type(uint256).max);
        assertEq(comet.borrowBalanceOf(alice), 0);
        comet.pause(false, false, true, false, false);
        service.setActionPaused(Service.Action.Borrow, false);
        assertTrue(service.isActionPaused(Service.Action.Borrow));
        vm.expectRevert(CometMainInterface.Paused.selector);
        borrow(10e6);
    }

    function testDeactivationAllowsRepaymentThenExit() external {
        deposit(alice, 2 ether);
        borrow(70e6);
        vm.expectRevert(CometMainInterface.Unauthorized.selector);
        service.setCollateralDeactivated(true);
        vm.prank(guardian);
        service.setCollateralDeactivated(true);
        vm.expectRevert(abi.encodeWithSelector(Service.ActionPaused.selector, Service.Action.CollateralSupply));
        deposit(alice, 1 ether);
        vm.expectRevert(abi.encodeWithSelector(Service.ActionPaused.selector, Service.Action.Borrow));
        borrow(1e6);
        vm.expectRevert(abi.encodeWithSelector(Service.ActionPaused.selector, Service.Action.CollateralTransfer));
        vm.prank(alice);
        comet.transferAsset(bob, address(0), 1 ether);
        vm.expectRevert(Service.CollateralDeactivated.selector);
        vm.prank(alice);
        comet.withdraw(address(0), 1 ether);
        vm.startPrank(alice);
        comet.supply(address(usdc), type(uint256).max);
        comet.withdraw(address(0), 2 ether);
        vm.stopPrank();
        vm.expectRevert(CometMainInterface.Unauthorized.selector);
        vm.prank(guardian);
        service.setCollateralDeactivated(false);
        service.setCollateralDeactivated(false);
        deposit(alice, 1 ether);
        borrow(10e6);
    }

    function testDeactivationKeepsLiquidationAndSaleAvailable() external {
        deposit(alice, 1 ether);
        borrow(70e6);
        vm.prank(guardian);
        service.setCollateralDeactivated(true);
        assertFalse(comet.isLiquidatable(alice));
        ltcSource.set(50e8);
        assertTrue(comet.isLiquidatable(alice));
        address[] memory accounts = new address[](1);
        accounts[0] = alice;
        comet.absorb(bob, accounts);
        assertEq(comet.borrowBalanceOf(alice), 0);
        uint256 quote = comet.quoteCollateral(address(0), 10e6);
        comet.buyCollateral(address(0), quote, 10e6, bob);
        assertEq(comet.accountedNative(), 1 ether - quote);
    }

    function testFuzzUtilizationBoundary(uint96 raw, bool internalTransfer) external {
        uint256 amount = bound(raw, 1e6, 300e6);
        comet.withdraw(address(usdc), 99900e6);
        usdc.mint(address(comet), 300e6);
        deposit(alice, 10 ether);
        if (amount > 200e6) vm.expectRevert(Service.ExceedsSupportedUtilization.selector);
        vm.prank(alice);
        if (internalTransfer) comet.transfer(bob, amount);
        else comet.withdraw(address(usdc), amount);
        assertEq(comet.borrowBalanceOf(alice), amount > 200e6 ? 0 : amount);
    }

    function testAtBoundaryLenderCanExitAndDebtCanBeRepaid() external {
        comet.withdraw(address(usdc), 99900e6);
        usdc.mint(address(comet), 300e6);
        deposit(alice, 10 ether);
        borrow(200e6);
        assertEq(comet.getUtilization(), 2e18);
        vm.expectRevert(Service.ExceedsSupportedUtilization.selector);
        borrow(1);
        comet.withdraw(address(usdc), 1e6);
        assertGt(comet.getUtilization(), 2e18);
        vm.prank(alice);
        comet.supply(address(usdc), type(uint256).max);
        assertEq(comet.borrowBalanceOf(alice), 0);
    }

    function testIdleMarketDoesNotCreateUnfundedInterest() external {
        uint64 beforeSupply = ext.totalsBasic().baseSupplyIndex;
        uint64 beforeBorrow = ext.totalsBasic().baseBorrowIndex;
        vm.warp(block.timestamp + 365 days);
        deposit(alice, 1 ether);
        assertEq(ext.totalsBasic().lastAccrualTime, block.timestamp);
        assertEq(ext.totalsBasic().baseSupplyIndex, beforeSupply);
        assertEq(ext.totalsBasic().baseBorrowIndex, beforeBorrow);
        assertEq(comet.getReserves(), 0);
        comet.withdraw(address(usdc), type(uint256).max);
        vm.warp(block.timestamp + 365 days);
        comet.accrueAccount(alice);
        assertEq(ext.totalsBasic().baseSupplyIndex, beforeSupply);
        assertEq(ext.totalsBasic().baseBorrowIndex, beforeBorrow);
    }

    function testFuzzZeroBaseMovementPreservesPrincipal(uint32 elapsed) external {
        usdc.mint(address(comet), 4000e6);
        comet.transfer(bob, 997e6);
        vm.warp(block.timestamp + bound(elapsed, 1, 365 days));
        comet.accrueAccount(bob);
        bytes32 beforeState = principalDigest();
        comet.supply(address(usdc), 0);
        comet.supplyTo(bob, address(usdc), type(uint256).max);
        comet.transfer(bob, 0);
        comet.withdraw(address(usdc), 0);
        assertEq(principalDigest(), beforeState);
    }

    function principalDigest() private view returns (bytes32) {
        (int104 self,,,,) = comet.userBasic(address(this));
        (int104 other,,,,) = comet.userBasic(bob);
        return keccak256(abi.encode(self, other, ext.totalsBasic(), comet.getReserves()));
    }
}

contract ServiceRoundingTest is LithiumCometFixture {
    function testExistingRoundingDifferenceIsPreservedAndDoesNotGrow() external {
        usdc.mint(address(comet), 4000e6);
        vm.warp(block.timestamp + 1 days);
        comet.accrueAccount(address(this));
        uint104 total = ext.totalsBasic().totalSupplyBase;
        comet.supply(address(usdc), 0);
        (int104 baseline,,,,) = comet.userBasic(address(this));
        assertEq(uint104(baseline) + 1, total);
        assertEq(ext.totalsBasic().totalSupplyBase, total);
        address next = deployCode("LithiumStableService.sol:LithiumStableService", abi.encode(config));
        vm.prank(proxyAdmin);
        TransparentUpgradeableProxy(payable(address(comet))).upgradeTo(next);
        comet.supply(address(usdc), 0);
        (int104 afterUpgrade,,,,) = comet.userBasic(address(this));
        assertEq(afterUpgrade, baseline);
        assertEq(ext.totalsBasic().totalSupplyBase, total);
    }
}

contract ServiceNativeControlsTest is NativeBaseFixture {
    function testExistingDebtAndCollateralRemainUsable() external {
        collateral(1000e6);
        borrow(5 ether);
        vm.warp(block.timestamp + 1 days);
        refresh();
        uint256 debt = market.borrowBalanceOf(alice);
        uint256 supplied = market.balanceOf(address(this));
        address next = deployCode("LithiumNativeService.sol:LithiumNativeService", abi.encode(config));
        vm.prank(proxyAdmin);
        TransparentUpgradeableProxy(payable(address(market))).upgradeTo(next);
        Service service = Service(payable(address(market)));
        assertEq(market.borrowBalanceOf(alice), debt);
        assertEq(market.balanceOf(address(this)), supplied);
        assertEq(market.accountedCollateral(), 1000e6);
        assertEq(market.accountedNative(), 105 ether);
        service.setActionPaused(Service.Action.Borrow, true);
        vm.expectRevert(abi.encodeWithSelector(Service.ActionPaused.selector, Service.Action.Borrow));
        borrow(0.1 ether);
        vm.startPrank(alice);
        market.supplyNative{value: debt}();
        market.withdraw(address(usdc), 1000e6);
        vm.stopPrank();
        assertEq(market.borrowBalanceOf(alice), 0);
        assertEq(market.accountedCollateral(), 0);
        assertEq(market.accountedNative(), address(market).balance);
    }
}
