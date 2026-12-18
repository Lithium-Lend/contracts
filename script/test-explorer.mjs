import test from 'node:test';
import assert from 'node:assert/strict';
import { classifyVerification, inspectVerification } from './lib/explorer-assurance.mjs';
import { expectedDeployment } from './lib/service-deployment.mjs';

test('active explorer targets include each service and its asset list exactly once', async () => {
  const { chainId, components, markets } = expectedDeployment('latest');
  assert.equal(chainId, 4441);
  assert.deepEqual(markets.map(m => m.id), ['usdc', 'usdt', 'zkltc', 'via']);
  const addresses = new Set(components.map(c => c.address.toLowerCase()));
  assert.equal(addresses.size, 33);
  assert.equal(components.length, addresses.size);
  for (const market of markets) {
    for (const address of [market.proxy, market.implementation, market.assetList]) {
      assert(addresses.has(address.toLowerCase()));
    }
  }
  for (const market of expectedDeployment(65692029).markets) {
    assert(!addresses.has(market.implementation.toLowerCase()));
  }
  const urls = [];
  const result = await inspectVerification(components[0], async url => {
    urls.push(new URL(url));
    return { status: 404, ok: false };
  });
  assert.equal(result.status, 'unknown');
  assert.equal(urls.length, 3);
  for (const url of [...urls, new URL(result.explorerUrl)]) {
    assert.equal(url.origin, 'https://explorer.testnet.liteforge.zeeve.net');
    assert(url.href.includes(components[0].address));
  }
});

test('full assurance requires published source and explicit consistent full flags', () => {
  const source = { source_code: 'contract A {}', is_verified: true, is_fully_verified: true, is_partially_verified: false };
  assert.equal(classifyVerification(source), 'full');
  assert.equal(classifyVerification({ ...source, is_partially_verified: true }), 'partial');
  assert.equal(classifyVerification({ ...source, is_fully_verified: undefined }), 'published-unclassified');
  assert.equal(classifyVerification({ ...source, source_code: '' }), 'unknown');
});
test('legacy publication and address flags cannot establish full verification', () => {
  assert.equal(classifyVerification(undefined, { is_contract: true, is_verified: true }), 'unknown');
  assert.equal(classifyVerification(undefined, undefined, { status: '1', result: [{ SourceCode: 'contract A {}' }] }), 'published-unclassified');
  assert.equal(classifyVerification(undefined, { is_contract: true, is_verified: false }), 'unverified');
});
test('explorer failures remain unknown and never become verified or unverified by inference', async () => {
  const result = await inspectVerification({ address: '0x01', role: 'test' }, async () => ({ status: 500, ok: false }));
  assert.equal(result.status, 'unknown');
  assert.deepEqual(result.httpStatus, { source: 500, address: 500, legacy: 500 });
});
