# Lithium lending markets

Compound III-derived markets with one borrowable asset and one collateral asset.
Each proxy maintains its own liquidity, balances, interest, and liquidation state.

| Implementation | Base asset | Collateral |
| --- | --- | --- |
| `LithiumStableService` | Six-decimal Lithium USDC | Native zkLTC |
| `LithiumStableService` | Six-decimal Lithium USDT | Native zkLTC |
| `LithiumStableService` | Six-decimal bridged USDC | Native zkLTC |
| `LithiumNativeService` | Native zkLTC | Six-decimal Lithium USDC |

Each stablecoin proxy has its own implementation instance and balances. The native
base implementation adds payable supply, repayment, and collateral purchases.
It tracks native cash separately from forced transfers and checks exact ERC20
collateral balance changes. Each implementation uses the pinned Comet interest,
principal, borrowing-power, and liquidation model.

The [shared implementation](src/service/LithiumMarketService.sol) retains the
stored principal for zero-value base supplies, transfers and withdrawals. A
transfer preserves both accounts. This avoids rounding principal through the
interest index when no units move. Interest can still accrue. Historical
principal totals and all four proxy addresses remain unchanged by the upgrade.

Use `isActionPaused(uint8)` to check the effective status of a specific action.
The original pause getters report the market-wide flags only.

| Value | Action |
| --- | --- |
| 0 | Supply the base asset or repay debt |
| 1 | Deposit collateral |
| 2 | Withdraw supplied base assets |
| 3 | Borrow |
| 4 | Withdraw collateral |
| 5 | Transfer a supplied balance |
| 6 | Transfer that creates debt |
| 7 | Transfer collateral |

When supply is positive, new borrowing cannot push utilization above 200%.
The 90% interest rate kink sets the point where rates begin to rise faster.

## Build and test

From the repository root, initialize the pinned dependencies and build both
test tokens before running the cross-compiler integration suite:

```sh
git submodule update --init --recursive
forge build src/testnet/LithiumUSDC.sol src/testnet/LithiumUSDT.sol
(cd vaults && forge build src/NativeLendingFeeVault.sol)
cd comet
forge fmt --check
forge build --sizes --skip test --skip script --extra-output storageLayout
node script/check-service-layout.mjs
forge test -vvv
node script/check-market-boundaries.mjs
node research/rate-simulation.mjs
node research/additional-market-simulation.mjs --check
```

The Comet workspace uses Solidity 0.8.15, London, IR compilation, and 200 optimizer
runs. Testnet tokens use Solidity 0.8.30 and Shanghai. Run live fork tests with
the explicit RPC settings documented in their test files.

## Deployments

- [USDC](deployments/liteforge-lith-usdc.json)
- [USDT](deployments/liteforge-usdt.json)
- [Native zkLTC](deployments/liteforge-zkltc.json)
- [USDT faucet token](../deployments/liteforge-lith-usdt-token.json)
- [Bridged USDC](deployments/liteforge-via-usdc.json)
- [Historical collateral cap upgrades](deployments/liteforge-collateral-cap-upgrades.json)
- [Current implementations and upgrade transactions](deployments/liteforge-service-upgrades.json)

On December 15, 2026, the LiteForge proxies switched to the service
implementations without initialization or asset transfers. Users retain
their collateral, lending positions and allowances.

| Market | Collateral cap across all wallets |
| --- | ---: |
| USDC | 1,000 zkLTC |
| USDT | 1,000 zkLTC |
| Bridged USDC | 1,000 zkLTC |
| zkLTC | 1,000,000 USDC |

Each cap is shared by all wallets in that market, not granted to each user.
The three zkLTC collateral caps are independent. A full cap blocks further
collateral deposits; existing positions and withdrawal checks remain in place.
Increasing it does not add lending cash, reserves, or liquidation buyers.
Caps constrain the exposure that may need liquidation during a common shock.
The 60% borrowing limit controls individual position leverage separately.

The [shared schedule](config/shared-collateral-caps.json) contains the same
candidate amounts for testnet and mainnet. These amounts provide testing capacity;
they are not a production risk assessment. Mainnet activation requires measured
liquidation liquidity, funded reserves and liquidators, and approved loss limits.
Any revised mainnet amounts must be tested through this same schedule first.

All four markets use 60% borrowing and 70% liquidation thresholds.
Their risk settings are for valueless LiteForge testing. Target reserves are a
collateral-sale threshold, not proof of a funded reserve balance.

The [compiler manifest](deployments/liteforge-additional-build.json) identifies
all 72 source units and their exact byte content. The relative source aliases
preserve compiler ordering. The manifest records the original deployment input
hash and the relative input hash separately. To reproduce the additional
markets' creation bytecode and metadata with the specified compiler:

```sh
node script/prepare-additional-build.mjs /path/to/solc-0.8.15 /tmp/lithium-build
node script/verify-additional.mjs usdt --check
node script/verify-additional.mjs zkltc --check
node script/verify-additional.mjs token --check
```

The local checks do not submit sources or poll the explorer. Full explorer
verification of the additional markets is incomplete. Historical deployment
records remain available in [history/](deployments/history/).

The cap upgrades reuse the same complete source input and preserve all other
constructor settings. Their [build manifest](deployments/liteforge-cap-upgrade-build.json)
records the compiler input and bytecode hashes. Reproduce and check it with:

```sh
node script/prepare-cap-upgrade-build.mjs /path/to/solc-0.8.15 /tmp/lithium-cap-build
node script/check-cap-upgrades.mjs
```

The compiler inputs above describe the earlier implementations. For the
service release, compare the creation input and runtime hashes against the
[service deployment record](deployments/liteforge-service-upgrades.json).

## Testnet assets

The [repository faucet table](../README.md#testnet-faucets) lists the Lithium
USDC and Lithium USDT contracts and their supported uses. Both are unbacked,
six-decimal test tokens. The [application faucet](https://www.lithiumlend.com/app/faucet)
uses a [dispenser](../src/testnet/LiteForgeTokenDispenser.sol) that sends
100 of each token per wallet every 24 hours with independent cooldowns.
It can refill its inventory through the underlying test tokens' faucets.
Bridged USDC has a separate token address and market.
Claims need native zkLTC gas and no token approval. Native zkLTC comes from the
[LitVM portal](https://testnet.litvm.com).

## Integration

Use the selected market's proxy and base-asset decimals. An approval or position
in one market does not grant allowance or collateral in another. Native base
transactions must use the payable methods exposed by `LithiumNativeService`.
The inherited nonpayable collateral-purchase method is disabled.

Price adapters require valid, fresh source rounds and normalize prices to eight
decimals. Native liquidity reads must use `accountedNative()`. Forced donations
are excluded from lending liquidity.

See [NOTICE.md](NOTICE.md) for the changes to upstream Comet and
[SECURITY.md](../SECURITY.md) for security reporting.
