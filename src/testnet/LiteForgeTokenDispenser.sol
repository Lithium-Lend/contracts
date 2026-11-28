// SPDX-License-Identifier: LicenseRef-Lithium-Proprietary
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

interface ITestTokenFaucet is IERC20 {
    function faucet() external returns (uint256);
    function nextFaucetAt(address account) external view returns (uint256);
}

/// @notice Distributes 100 existing Lithium test tokens per asset and wallet every 24 hours.
contract LiteForgeTokenDispenser {
    using SafeERC20 for IERC20;

    uint256 public constant faucetAmount = 100e6;
    uint256 public constant faucetCooldown = 1 days;

    address public immutable usdc;
    address public immutable usdt;
    mapping(address token => mapping(address account => uint256 timestamp)) private walletCooldowns;

    error WrongChain(uint256 chainId);
    error InvalidTokens();
    error UnsupportedToken(address token);
    error ClaimUnavailable(uint256 nextClaimAt);

    event FaucetClaimed(address indexed token, address indexed account, uint256 amount, uint256 nextClaimAt);

    constructor(address usdc_, address usdt_) {
        if (block.chainid != 4441) revert WrongChain(block.chainid);
        if (usdc_ == usdt_ || usdc_.code.length == 0 || usdt_.code.length == 0) revert InvalidTokens();
        usdc = usdc_;
        usdt = usdt_;
    }

    function supportsToken(address token) public view returns (bool) {
        return token == usdc || token == usdt;
    }

    /// @notice Earliest claim time based on both the wallet cooldown and reserve availability.
    function nextFaucetAt(address token, address account) external view returns (uint256 nextClaimAt) {
        if (!supportsToken(token)) revert UnsupportedToken(token);
        nextClaimAt = walletCooldowns[token][account];
        if (IERC20(token).balanceOf(address(this)) < faucetAmount) {
            uint256 refillAt = ITestTokenFaucet(token).nextFaucetAt(address(this));
            if (refillAt > nextClaimAt) nextClaimAt = refillAt;
        }
    }

    /// @notice Sends an allocation to the caller. An empty reserve refills through the token's faucet.
    function faucet(address token) external returns (uint256 amount) {
        if (!supportsToken(token)) revert UnsupportedToken(token);
        uint256 availableAt = walletCooldowns[token][msg.sender];
        if (block.timestamp < availableAt) revert ClaimUnavailable(availableAt);

        uint256 nextClaimAt = block.timestamp + faucetCooldown;
        walletCooldowns[token][msg.sender] = nextClaimAt;
        if (IERC20(token).balanceOf(address(this)) < faucetAmount) {
            uint256 refillAt = ITestTokenFaucet(token).nextFaucetAt(address(this));
            if (block.timestamp < refillAt) revert ClaimUnavailable(refillAt);
            ITestTokenFaucet(token).faucet();
        }

        amount = faucetAmount;
        IERC20(token).safeTransfer(msg.sender, amount);
        emit FaucetClaimed(token, msg.sender, amount, nextClaimAt);
    }
}
