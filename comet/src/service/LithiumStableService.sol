// SPDX-License-Identifier: GPL-2.0-or-later
// Derived from Compound III, copyright (c) 2025 Compound Labs.
// See ../../NOTICE.md for the pinned source and modification scope.
pragma solidity 0.8.15;

import {LithiumMarketService} from "./LithiumMarketService.sol";
import {IERC20NonStandard} from "comet/interfaces/IERC20NonStandard.sol";

/// @notice Six-decimal ERC-20 base with native zkLTC collateral.
contract LithiumStableService is LithiumMarketService {
    // Append only after the existing market-specific cash accounting.
    Controls private controls;

    constructor(Configuration memory config) LithiumMarketService(config, false) {}

    function _controls() internal view override returns (Controls storage) {
        return controls;
    }

    function _baseCash() internal view override returns (uint256) {
        return IERC20NonStandard(baseToken).balanceOf(address(this));
    }

    function supplyNativeInternal(address dst) internal override {
        if (isSupplyPaused()) revert Paused();
        if (dst == address(0) || dst == address(this) || msg.value == 0) revert InvalidNativeValue();
        supplyCollateral(msg.sender, dst, NATIVE_ASSET, safe128(msg.value));
    }

    function getCollateralReserves(address asset) public view override returns (uint256) {
        if (asset != NATIVE_ASSET) revert BadAsset();
        return accountedNative - totalsCollateral[asset].totalSupplyAsset;
    }

    function doTransferIn(address asset, address from, uint256 amount) internal override returns (uint256) {
        if (asset == NATIVE_ASSET) {
            if (from != msg.sender || amount == 0 || amount != msg.value) revert InvalidNativeValue();
            accountedNative += amount;
            return amount;
        }
        uint256 preTransferBalance = IERC20NonStandard(asset).balanceOf(address(this));
        IERC20NonStandard(asset).transferFrom(from, address(this), amount);
        bool success;
        assembly ("memory-safe") {
            switch returndatasize()
            case 0 {
                // This is a non-standard ERC-20
                success := not(0) // set success to true
            }
            case 32 {
                // This is a compliant ERC-20
                returndatacopy(0, 0, 32)
                success := mload(0) // Set `success = returndata` of override external call
            }
            default {
                // This is an excessively non-compliant ERC-20, revert.
                revert(0, 0)
            }
        }
        if (!success) revert TransferInFailed();
        uint256 received = IERC20NonStandard(asset).balanceOf(address(this)) - preTransferBalance;
        if (received != amount) revert TransferInFailed();
        return received;
    }

    function doTransferOut(address asset, address to, uint256 amount) internal override {
        if (to == address(0) || to == address(this)) revert TransferOutFailed();
        if (asset == NATIVE_ASSET) {
            accountedNative -= amount;
            (bool sent,) = payable(to).call{value: amount}("");
            if (!sent) revert NativeTransferFailed();
            return;
        }
        uint256 balanceBefore = IERC20NonStandard(asset).balanceOf(address(this));
        IERC20NonStandard(asset).transfer(to, amount);
        bool success;
        assembly ("memory-safe") {
            switch returndatasize()
            case 0 {
                // This is a non-standard ERC-20
                success := not(0) // set success to true
            }
            case 32 {
                // This is a compliant ERC-20
                returndatacopy(0, 0, 32)
                success := mload(0) // Set `success = returndata` of override external call
            }
            default {
                // This is an excessively non-compliant ERC-20, revert.
                revert(0, 0)
            }
        }
        if (!success) revert TransferOutFailed();
        uint256 balanceAfter = IERC20NonStandard(asset).balanceOf(address(this));
        if (balanceAfter > balanceBefore || balanceBefore - balanceAfter != amount) revert TransferOutFailed();
    }

    function buyCollateral(address asset, uint256 minAmount, uint256 baseAmount, address recipient)
        external
        override
        nonReentrant
    {
        _purchase(asset, minAmount, baseAmount, recipient);
    }

    function approveThis(address manager, address asset, uint256 amount) external override {
        if (msg.sender != governor) revert Unauthorized();

        // External allowances on the base asset would bypass tracked operations.
        if (asset == NATIVE_ASSET || asset == baseToken || asset == address(this)) revert BadAsset();
        IERC20NonStandard(asset).approve(manager, amount);
    }
}
