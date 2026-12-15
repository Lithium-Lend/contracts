import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';
import { same } from './chain-attestation.mjs';

const read = file => JSON.parse(readFileSync(new URL('../../comet/' + file, import.meta.url)));
const release = read('deployments/liteforge-service-upgrades.json');

function addBridgedMarket(expected) {
  const via = read('deployments/liteforge-via-usdc.json');
  const { environment: config } = read('config/liteforge.via-usdc.json');
  const contracts = name => via.transactions.filter(t => t.contractName === name);
  const [baseFeed, collateralFeed] = contracts('LithiumCometPriceFeed');
  const admin = contracts('ProxyAdmin')[0];
  for (const t of via.transactions) {
    if (t.contractName === 'LithiumComet') continue;
    const entry = { address: t.address, role: 'via ' + t.contractName, codeHash: t.runtimeCodeHash };
    if (t === admin) entry.owner = via.upgradeOwner;
    expected.components.push(entry);
  }
  for (const [feed, symbol] of [[baseFeed, 'USDC'], [collateralFeed, 'ZKLTC']]) {
    const source = config['COMET_' + symbol + '_USD_FEED'];
    const oracle = expected.oracles.find(o => same(o.address, source));
    expected.adapters.push({ address: feed.address, source, sourceDecimals: oracle.decimals, maxStaleness: config['COMET_' + symbol + '_MAX_STALENESS'] });
  }
  expected.markets.push({
    id: 'via', proxy: via.comet, implementation: contracts('LithiumComet')[0].address, admin: admin.address,
    governor: via.governor, pauseGuardian: via.pauseGuardian, baseToken: via.baseToken,
    baseTokenPriceFeed: baseFeed.address, extensionDelegate: contracts('CometExt')[0].address,
    collateralToken: via.collateralToken, collateralPriceFeed: collateralFeed.address,
    supplyCap: config.COMET_ZKLTC_SUPPLY_CAP, borrowCollateralFactor: config.COMET_BORROW_COLLATERAL_FACTOR,
    liquidateCollateralFactor: config.COMET_LIQUIDATION_COLLATERAL_FACTOR, liquidationFactor: config.COMET_LIQUIDATION_FACTOR,
  });
}

// Preserve the historical baseline. The four proxy switches landed in separate blocks.
export function expectedDeployment(tag) {
  const expected = read('config/liteforge-attestation.json');
  assert.equal(release.chainId, expected.chainId);
  assert.deepEqual(release.markets.map(m => m.id), ['usdc', 'usdt', 'zkltc', 'via']);
  for (const update of release.markets) {
    if (tag !== 'latest' && BigInt(tag) < BigInt(update.upgrade.block)) continue;
    if (update.id === 'via') addBridgedMarket(expected);
    const market = expected.markets.find(m => m.id === update.id);
    assert(same(market.proxy, update.proxy) && same(market.admin, update.admin));
    assert(same(market.implementation, update.previousImplementation));
    expected.components = expected.components.filter(c => !same(c.address, market.implementation) && (!market.assetList || !same(c.address, market.assetList)));
    market.implementation = update.implementation;
    market.assetList = update.assetList;
    market.serviceControls = true;
    expected.components.push(
      { address: update.implementation, role: update.id + ' implementation', codeHash: update.runtimeCodeHash },
      { address: update.assetList, role: update.id + ' asset list', codeHash: update.assetListCodeHash },
    );
  }
  return expected;
}
