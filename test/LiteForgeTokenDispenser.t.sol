// SPDX-License-Identifier: LicenseRef-Lithium-Proprietary
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {LiteForgeTokenDispenser} from "../src/testnet/LiteForgeTokenDispenser.sol";
import {LithiumUSDC} from "../src/testnet/LithiumUSDC.sol";
import {LithiumUSDT} from "../src/testnet/LithiumUSDT.sol";

contract LiteForgeTokenDispenserTest is Test {
    LithiumUSDC private usdc;
    LithiumUSDT private usdt;
    LiteForgeTokenDispenser private dispenser;
    address private constant ALICE = address(0xa11ce);
    address private constant BOB = address(0xb0b);
    uint256 private constant CLAIM = 100e6;

    function setUp() public {
        vm.chainId(4441);
        vm.warp(1_800_000_000);
        usdc = new LithiumUSDC(address(this));
        usdt = new LithiumUSDT(address(this));
        dispenser = new LiteForgeTokenDispenser(address(usdc), address(usdt));
    }

    function testClaimsBothAssetsIndependentlyAndOnlyToCaller() public {
        vm.startPrank(ALICE);
        assertEq(dispenser.faucet(address(usdc)), CLAIM);
        assertEq(dispenser.faucet(address(usdt)), CLAIM);
        vm.stopPrank();
        assertEq(usdc.balanceOf(ALICE), CLAIM);
        assertEq(usdt.balanceOf(ALICE), CLAIM);
        assertEq(usdc.balanceOf(address(dispenser)), 9_900e6);
        assertEq(usdt.balanceOf(address(dispenser)), 9_900e6);
        assertEq(usdc.nextFaucetAt(ALICE), 0);
        assertEq(usdt.nextFaucetAt(ALICE), 0);

        vm.prank(BOB);
        dispenser.faucet(address(usdc));
        assertEq(usdc.balanceOf(BOB), CLAIM);
    }

    function testWalletCanClaimAgainExactlyAfterOneDay() public {
        vm.prank(ALICE);
        dispenser.faucet(address(usdc));
        uint256 nextClaim = block.timestamp + 1 days;
        assertEq(dispenser.nextFaucetAt(address(usdc), ALICE), nextClaim);
        vm.warp(nextClaim - 1);
        vm.expectRevert(abi.encodeWithSelector(LiteForgeTokenDispenser.ClaimUnavailable.selector, nextClaim));
        vm.prank(ALICE);
        dispenser.faucet(address(usdc));
        vm.warp(nextClaim);
        vm.prank(ALICE);
        dispenser.faucet(address(usdc));
        assertEq(usdc.balanceOf(ALICE), 2 * CLAIM);
    }

    function testExhaustedReserveReturnsRefillTimeAndRetries() public {
        for (uint160 i = 1; i <= 100; ++i) {
            vm.prank(address(1000 + i));
            dispenser.faucet(address(usdc));
        }
        assertEq(usdc.balanceOf(address(dispenser)), 0);
        uint256 refillAt = block.timestamp + 1 days;
        assertEq(dispenser.nextFaucetAt(address(usdc), ALICE), refillAt);
        vm.expectRevert(abi.encodeWithSelector(LiteForgeTokenDispenser.ClaimUnavailable.selector, refillAt));
        vm.prank(ALICE);
        dispenser.faucet(address(usdc));
        vm.warp(refillAt);
        vm.prank(ALICE);
        dispenser.faucet(address(usdc));
        assertEq(usdc.balanceOf(ALICE), CLAIM);
        assertEq(usdc.balanceOf(address(dispenser)), 9_900e6);
    }

    function testUnsupportedTokenReverts() public {
        vm.expectRevert(abi.encodeWithSelector(LiteForgeTokenDispenser.UnsupportedToken.selector, address(0)));
        dispenser.faucet(address(0));
    }

    function testConstructorRejectsOtherChains() public {
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(LiteForgeTokenDispenser.WrongChain.selector, 1));
        new LiteForgeTokenDispenser(address(usdc), address(usdt));
    }
}
