// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.15;

import {Test} from "forge-std/Test.sol";
import {ProxyAdmin} from "comet/vendor/proxy/transparent/ProxyAdmin.sol";
import {TransparentUpgradeableProxy} from "comet/vendor/proxy/transparent/TransparentUpgradeableProxy.sol";
import {LithiumMarketService as Market} from "../src/service/LithiumMarketService.sol";
import {NativeBaseFixture} from "./LithiumNativeBaseComet.t.sol";

/// @dev The vault and market compile with different solc versions. Build the vault in ../vaults first.
interface INativeServiceVault {
    error Slippage();
    error DeadlineExpired();
    error InsufficientLiquidity();
    function market() external view returns (Market);
    function feeRecipient() external view returns (address);
    function balanceOf(address) external view returns (uint256);
    function totalAssets() external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function accounting() external view returns (uint256 assets, uint256 principal, uint256 index, bool healthy);
    function trackedPrincipal() external view returns (uint256);
    function checkpointIndex() external view returns (uint256);
    function roundingLossCarry() external view returns (uint256);
    function feeNumeratorCarry() external view returns (uint256);
    function pendingFeeShares() external view returns (uint256);
    function liquidAssets() external view returns (uint256);
    function recoveryMode() external view returns (bool);
    function isShutdown() external view returns (bool);
    function maxDeposit(address) external view returns (uint256);
    function maxRedeem(address) external view returns (uint256);
    function maxWithdraw(address) external view returns (uint256);
    function previewDeposit(uint256) external view returns (uint256);
    function previewMint(uint256) external view returns (uint256);
    function previewWithdraw(uint256) external view returns (uint256);
    function previewRedeem(uint256) external view returns (uint256);
    function depositWithMinShares(uint256, address, uint256, uint256) external payable returns (uint256);
    function mintWithMaxAssets(uint256, address, uint256, uint256) external payable returns (uint256);
    function withdrawWithMaxShares(uint256, address, address, uint256, uint256) external returns (uint256);
    function redeemWithMinAssets(uint256, address, address, uint256, uint256) external returns (uint256);
}

abstract contract VaultChecks is Test {
    INativeServiceVault internal vault;

    function snapshotVault(address holder) internal view returns (bytes32) {
        (uint256 assets, uint256 principal, uint256 index, bool healthy) = vault.accounting();
        assertTrue(healthy);
        assertEq(vault.market().borrowBalanceOf(address(vault)), 0);
        assertEq(vault.market().balanceOf(address(vault)), assets);
        assertEq(vault.totalAssets(), assets);
        bytes32 book = keccak256(
            abi.encode(
                assets,
                principal,
                index,
                vault.totalSupply(),
                vault.liquidAssets(),
                vault.isShutdown(),
                vault.recoveryMode(),
                address(vault).balance
            )
        );
        bytes32 fees = keccak256(
            abi.encode(
                vault.trackedPrincipal(),
                vault.checkpointIndex(),
                vault.roundingLossCarry(),
                vault.feeNumeratorCarry(),
                vault.pendingFeeShares(),
                vault.balanceOf(vault.feeRecipient())
            )
        );
        return keccak256(
            abi.encode(
                book,
                fees,
                holder.balance,
                vault.balanceOf(holder),
                vault.maxDeposit(holder),
                vault.maxWithdraw(holder),
                vault.previewWithdraw(vault.maxWithdraw(holder)),
                vault.maxRedeem(holder),
                vault.previewRedeem(vault.balanceOf(holder))
            )
        );
    }

    function enter(address holder, uint256 assets) internal {
        uint256 shares = vault.previewDeposit(assets);
        uint256 oldShares = vault.balanceOf(holder);
        uint256 wallet = holder.balance;
        assertGt(shares, 0);
        vm.prank(holder);
        assertEq(vault.depositWithMinShares{value: assets}(assets, holder, shares, block.timestamp), shares);
        assertEq(wallet - holder.balance, assets);
        assertEq(vault.balanceOf(holder), oldShares + shares);
        assertEq(vault.market().borrowBalanceOf(address(vault)), 0);
    }

    function exit(address holder, bool redeem) internal {
        uint256 wallet = holder.balance;
        uint256 shares = vault.balanceOf(holder);
        uint256 assets = vault.previewRedeem(shares);
        assertGt(assets, 0);
        assertEq(vault.maxWithdraw(holder), assets);
        uint256 burned = redeem ? shares : vault.previewWithdraw(assets);
        vm.prank(holder);
        if (redeem) {
            assertEq(vault.redeemWithMinAssets(shares, holder, holder, assets, block.timestamp), assets);
        } else {
            assertEq(vault.withdrawWithMaxShares(assets, holder, holder, burned, block.timestamp), burned);
        }
        assertEq(holder.balance, wallet + assets);
        assertEq(vault.balanceOf(holder), shares - burned);
        assertEq(vault.market().borrowBalanceOf(address(vault)), 0);
    }
}

contract ServiceVaultTest is NativeBaseFixture, VaultChecks {
    function setUp() public override {
        super.setUp();
        vm.setEvmVersion("prague");
        collateral(25_000e6);
        borrow(30 ether);
        vault = INativeServiceVault(
            deployCode(
                "../vaults/out/NativeLendingFeeVault.sol/NativeLendingFeeVault.json",
                abi.encode(address(market), guardian, guardian, 10_000 ether, "Lithium zkLTC Vault", "lvzkLTC")
            )
        );
        enter(bob, 10 ether + 7);
    }

    function upgrade(uint256 elapsed) internal {
        vm.warp(block.timestamp + elapsed);
        refresh();
        bytes32 beforeUpgrade = snapshotVault(bob);
        address next = deployCode("LithiumNativeService.sol:LithiumNativeService", abi.encode(config));
        vm.prank(proxyAdmin);
        TransparentUpgradeableProxy(payable(address(market))).upgradeTo(next);
        assertEq(snapshotVault(bob), beforeUpgrade);
    }

    // Exercise a non-integral exchange rate with accrued fees and an existing depositor.
    function testFuzzSameBlockQuotesSurviveZeroMovement(uint96 seed, uint32 age, bool redeem) public {
        uint256 assets = bound(uint256(seed), 1e14, 10 ether);
        upgrade(bound(uint256(age), 1, 365 days));
        assertGt(vault.pendingFeeShares(), 0);
        uint256 quoted = vault.previewDeposit(assets);
        bytes32 beforeTransfer = snapshotVault(bob);
        (int104 sender,,,,) = market.userBasic(address(this));
        assertTrue(market.transfer(address(vault), 0));
        (int104 afterSender,,,,) = market.userBasic(address(this));
        assertEq(afterSender, sender);
        assertEq(snapshotVault(bob), beforeTransfer);
        assertEq(vault.previewDeposit(assets), quoted);
        exit(bob, redeem);
        vm.deal(bob, assets);
        enter(bob, assets);
        exit(bob, !redeem);
    }

    function testExactWalletDepositAndMintAfterAccrual() public {
        upgrade(7 days);
        uint256 assets = 1 ether + 17;
        vm.deal(bob, assets);
        uint256 quote = vault.previewDeposit(assets);
        assertTrue(market.transfer(address(vault), 0));
        assertEq(vault.previewDeposit(assets), quote);
        enter(bob, assets);
        assertEq(bob.balance, 0);
        uint256 shares = vault.balanceOf(bob);
        uint256 cost = vault.previewMint(quote);
        vm.deal(bob, cost);
        vm.prank(bob);
        assertEq(vault.mintWithMaxAssets{value: cost}(quote, bob, cost, block.timestamp), cost);
        assertEq(vault.balanceOf(bob), shares + quote);
        assertEq(bob.balance, 0);
        exit(bob, true);
    }

    function testQuoteBoundsAndDeadlineRollBack() public {
        upgrade(7 days);
        bytes32 original = snapshotVault(bob);
        uint256 shares = vault.balanceOf(bob);
        uint256 assets = vault.previewRedeem(shares);
        uint256 cost = vault.previewWithdraw(assets);
        uint256 quote = vault.previewDeposit(1 ether);
        vm.startPrank(bob);
        vm.expectRevert(INativeServiceVault.Slippage.selector);
        vault.depositWithMinShares{value: 1 ether}(1 ether, bob, quote + 1, block.timestamp);
        vm.expectRevert(INativeServiceVault.Slippage.selector);
        vault.withdrawWithMaxShares(assets, bob, bob, cost - 1, block.timestamp);
        vm.expectRevert(INativeServiceVault.Slippage.selector);
        vault.redeemWithMinAssets(shares, bob, bob, assets + 1, block.timestamp);
        vm.expectRevert(INativeServiceVault.DeadlineExpired.selector);
        vault.redeemWithMinAssets(shares, bob, bob, assets, block.timestamp - 1);
        vm.stopPrank();
        assertEq(snapshotVault(bob), original);
    }

    function testLiquidityBoundPreservesSharesUntilCashReturns() public {
        upgrade(7 days);
        uint256 shares = vault.balanceOf(bob);
        uint256 quote = vault.previewRedeem(shares);
        borrow(85 ether);
        assertLt(vault.maxWithdraw(bob), quote);
        bytes32 original = snapshotVault(bob);
        vm.prank(bob);
        vm.expectRevert(INativeServiceVault.InsufficientLiquidity.selector);
        vault.redeemWithMinAssets(shares, bob, bob, quote, block.timestamp);
        assertEq(snapshotVault(bob), original);
        vm.prank(alice);
        market.supplyNative{value: 85 ether}();
        exit(bob, true);
    }

    function testGlobalPausesAndBorrowOnlyPause() public {
        upgrade(7 days);
        market.pause(true, false, true, false, false);
        assertEq(vault.maxDeposit(bob), 0);
        assertEq(vault.maxWithdraw(bob), 0);
        assertEq(vault.maxRedeem(bob), 0);
        market.pause(false, false, false, false, false);
        vault.market().setActionPaused(Market.Action.Borrow, true);
        exit(bob, false);
    }

    function testIndividualPauseEnforcementIsAtomic() public {
        upgrade(7 days);
        Market m = vault.market();
        m.setActionPaused(Market.Action.BaseSupply, true);
        emit log_named_uint("maxDeposit during BaseSupply pause", vault.maxDeposit(bob));
        bytes32 paused = snapshotVault(bob);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(Market.ActionPaused.selector, Market.Action.BaseSupply));
        vault.depositWithMinShares{value: 1 ether}(1 ether, bob, 0, block.timestamp);
        assertEq(snapshotVault(bob), paused);
        m.setActionPaused(Market.Action.BaseSupply, false);
        m.setActionPaused(Market.Action.LenderWithdrawal, true);
        emit log_named_uint("maxWithdraw during LenderWithdrawal pause", vault.maxWithdraw(bob));
        emit log_named_uint("maxRedeem during LenderWithdrawal pause", vault.maxRedeem(bob));
        paused = snapshotVault(bob);
        uint256 shares = vault.balanceOf(bob);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(Market.ActionPaused.selector, Market.Action.LenderWithdrawal));
        vault.redeemWithMinAssets(shares, bob, bob, 0, block.timestamp);
        assertEq(snapshotVault(bob), paused);
        m.setActionPaused(Market.Action.LenderWithdrawal, false);
        exit(bob, true);
    }
}

/// @dev Opt in with LITHIUM_VAULT_FORK after running script/prepare-service-fork.mjs.
/// Existing holders are read only. Only a fresh synthetic account enters and exits.
contract ServiceVaultForkTest is VaultChecks {
    bytes32 constant IMPLEMENTATION = bytes32(uint256(keccak256("eip1967.proxy.implementation")) - 1);
    bytes32 constant ADMIN = bytes32(uint256(keccak256("eip1967.proxy.admin")) - 1);

    function reconcile(address[] memory accounts) internal view returns (bytes32 digest, uint256 active) {
        uint256 sum;
        address previous;
        for (uint256 i; i < accounts.length; ++i) {
            address holder = accounts[i];
            require(holder > previous, "unsorted or duplicate holder");
            previous = holder;
            uint256 shares = vault.balanceOf(holder);
            digest = keccak256(abi.encode(digest, holder, shares));
            sum += shares;
            if (shares > 0) ++active;
        }
        assertEq(sum, vault.totalSupply(), "share supply not reconciled");
        assertGt(active, 0);
    }

    function upgradeNative(string memory data) internal {
        address proxy = address(vault.market());
        assertEq(proxy, vm.parseJsonAddress(data, ".vault.market"));
        assertEq(proxy, vm.parseJsonAddress(data, ".markets[2].proxy"));
        address previous = vm.parseJsonAddress(data, ".markets[2].implementation");
        address admin = vm.parseJsonAddress(data, ".markets[2].admin");
        address owner = vm.parseJsonAddress(data, ".markets[2].owner");
        assertEq(previous.codehash, vm.parseJsonBytes32(data, ".markets[2].runtime"));
        assertEq(address(uint160(uint256(vm.load(proxy, IMPLEMENTATION)))), previous);
        assertEq(address(uint160(uint256(vm.load(proxy, ADMIN)))), admin);
        assertEq(ProxyAdmin(admin).owner(), owner);
        assertEq(vault.market().baseToken(), address(0));
        address next =
            deployCode("LithiumNativeService.sol:LithiumNativeService", vm.parseJsonBytes(data, ".markets[2].args"));
        assertLe(next.code.length, 24576);
        vm.record();
        vm.prank(owner);
        ProxyAdmin(admin).upgrade(TransparentUpgradeableProxy(payable(proxy)), next);
        (, bytes32[] memory writes) = vm.accesses(proxy);
        assertEq(writes.length, 1);
        assertEq(writes[0], IMPLEMENTATION);
        assertEq(address(uint160(uint256(vm.load(proxy, IMPLEMENTATION)))), next);
        (, bytes32[] memory vaultWrites) = vm.accesses(address(vault));
        assertEq(vaultWrites.length, 0);
    }

    function testPublishedVaultStateAndExactExits() public {
        if (!vm.envOr("LITHIUM_VAULT_FORK", false)) {
            vm.skip(true);
            return;
        }
        string memory data = vm.readFile("cache/service-fork.json");
        uint256 height = vm.parseJsonUint(data, ".block");
        vm.createSelectFork(vm.envOr("LITEFORGE_RPC_URL", string("litvm_liteforge")), height);
        vm.setEvmVersion("prague");
        assertEq(block.chainid, 4441);
        assertEq(block.number, height);
        vault = INativeServiceVault(vm.parseJsonAddress(data, ".vault.proxy"));
        assertEq(address(vault).codehash, vm.parseJsonBytes32(data, ".vault.runtime"));
        address[] memory accounts = vm.parseJsonAddressArray(data, ".vault.accounts");
        (bytes32 beforeShares, uint256 active) = reconcile(accounts);
        address depositor = makeAddr("native-vault-upgrade-depositor");
        assertEq(vault.balanceOf(depositor), 0);
        bytes32 original = snapshotVault(depositor);
        uint256 assets = 1 ether;
        assertGe(vault.maxDeposit(depositor), assets);
        uint256 quote = vault.previewDeposit(assets);
        upgradeNative(data);
        assertEq(snapshotVault(depositor), original, "vault accounting changed");
        assertEq(vault.previewDeposit(assets), quote);
        (bytes32 afterShares, uint256 afterActive) = reconcile(accounts);
        assertEq(beforeShares, afterShares, "vault share balance changed");
        assertEq(active, afterActive);
        emit log_named_uint("Block", height);
        emit log_named_uint("Holder candidates", accounts.length);
        emit log_named_uint("Active shareholders", active);
        emit log_named_bytes32("Share digest", beforeShares);
        emit log_named_uint("Assets (wei)", vault.totalAssets());
        emit log_named_uint("Liquid (wei)", vault.liquidAssets());
        emit log_named_uint("Supply (raw shares)", vault.totalSupply());
        emit log_named_uint("Pending fee shares", vault.pendingFeeShares());
        vm.deal(depositor, assets);
        enter(depositor, assets);
        uint256 saved = vm.snapshotState();
        exit(depositor, false);
        emit log_named_uint("Max withdrawal (wei)", depositor.balance);
        emit log_named_uint("Residual shares after withdrawal", vault.balanceOf(depositor));
        assertTrue(vm.revertToState(saved));
        exit(depositor, true);
        emit log_named_uint("Full redemption (wei)", depositor.balance);
        assertEq(vault.balanceOf(depositor), 0);
    }
}
