// SPDX-License-Identifier: GPL-2.0-or-later
// Derived from Compound III, copyright (c) 2025 Compound Labs.
// See ../../NOTICE.md for the pinned source and modification scope.
pragma solidity 0.8.15;

import {LithiumMarketService} from "./LithiumMarketService.sol";
import {IERC20NonStandard} from "comet/interfaces/IERC20NonStandard.sol";

/// @notice Native zkLTC base with USDC collateral.
contract LithiumNativeService is LithiumMarketService {
    uint256 public accountedCollateral;
    event FundReservesNative(address indexed from, uint256 amount);

    // Append only after the existing market-specific cash accounting.
    Controls private controls;

    constructor(Configuration memory config) LithiumMarketService(config, true) {}

    function _controls() internal view override returns (Controls storage) {
        return controls;
    }

    function _baseCash() internal view override returns (uint256) {
        return accountedNative;
    }

    function supplyNativeInternal(address dst) internal override {
        if (isSupplyPaused()) revert Paused();
        if (dst == address(0) || dst == address(this) || msg.value == 0) revert InvalidNativeValue();
        supplyBase(msg.sender, dst, msg.value);
    }

    function fundReservesNative() external payable nonReentrant {
        if (msg.value == 0) revert InvalidNativeValue();
        accrueInternal();
        accountedNative += msg.value;
        emit FundReservesNative(msg.sender, msg.value);
    }

    function getCollateralReserves(address asset) public view override returns (uint256) {
        getAssetInfoByAddress(asset);
        return accountedCollateral - totalsCollateral[asset].totalSupplyAsset;
    }

    function doTransferIn(address asset, address from, uint256 amount) internal override returns (uint256) {
        if (asset == NATIVE_ASSET) {
            if (from != msg.sender || amount == 0 || amount != msg.value) revert InvalidNativeValue();
            accountedNative += amount;
            return amount;
        }
        getAssetInfoByAddress(asset);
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
        accountedCollateral += received;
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
        getAssetInfoByAddress(asset);
        accountedCollateral -= amount;
        uint256 balanceBefore = IERC20NonStandard(asset).balanceOf(address(this));
        uint256 recipientBefore = IERC20NonStandard(asset).balanceOf(to);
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
        uint256 recipientAfter = IERC20NonStandard(asset).balanceOf(to);
        if (recipientAfter < recipientBefore || recipientAfter - recipientBefore != amount) revert TransferOutFailed();
    }

    function buyCollateral(address, uint256, uint256, address) external pure override {
        revert NativeSupplyRequired();
    }

    function buyCollateralNative(address asset, uint256 minAmount, address recipient) external payable nonReentrant {
        _purchase(asset, minAmount, msg.value, recipient);
    }

    function approveThis(address manager, address asset, uint256 amount) external override {
        if (msg.sender != governor) revert Unauthorized();

        // External allowances on tracked collateral or receipt tokens would bypass accounting.
        if (asset == NATIVE_ASSET || asset == getAssetInfo(0).asset || asset == address(this)) revert BadAsset();
        IERC20NonStandard(asset).approve(manager, amount);
    }
}
