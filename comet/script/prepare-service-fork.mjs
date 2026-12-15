import assert from "node:assert/strict";
import { mkdirSync, readFileSync, writeFileSync, existsSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";

const rpc = process.env.LITEFORGE_RPC_URL || "https://rpc.testnet.liteforge.zeeve.net/";
const output = new URL("../cache/service-fork.json", import.meta.url);
const read = name => JSON.parse(readFileSync(new URL("../deployments/liteforge-" + name + ".json", import.meta.url)));
const hex = n => "0x" + n.toString(16);

async function request(payload) {
  for (let attempt = 0; ; ++attempt) {
    try {
      const response = await fetch(rpc, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(30000),
      });
      if (response.status === 429 && attempt < 4) {
        const retry = Number(response.headers.get("retry-after")) || 0;
        await sleep(1000 * Math.max(retry, 2 ** (attempt + 1)));
        continue;
      }
      if (!response.ok) throw Error("LiteForge HTTP " + response.status);
      return await response.json();
    } catch (error) {
      if (attempt === 4) throw error;
      await sleep(1000 * 2 ** attempt);
    }
  }
}

async function call(method, params) {
  const { result, error } = await request({ jsonrpc: "2.0", method, params, id: 1 });
  if (error || result == null) throw Error(method + " " + JSON.stringify(error));
  return result;
}

assert.equal(Number(await call("eth_chainId", [])), 4441);
const caps = read("collateral-cap-upgrades");
const via = read("via-usdc");
const tx = via.transactions.find(t => t.contractName === "LithiumComet");
const record = await call("eth_getTransactionByHash", [tx.transactionHash]);
const receipt = await call("eth_getTransactionReceipt", [tx.transactionHash]);
assert.equal(receipt.contractAddress.toLowerCase(), tx.address.toLowerCase());

const markets = caps.markets.map(m => {
  const deployment = read(m.id === "usdc" ? "lith-usdc" : m.id);
  assert.equal(deployment.comet.toLowerCase(), m.proxy.toLowerCase());
  return {
    id: m.id, proxy: m.proxy, admin: m.proxyAdmin, implementation: m.implementation,
    owner: m.owner, runtime: m.transactions[0].runtimeCodeHash, args: m.constructorArgs,
    base: deployment.baseToken, first: Math.min(...deployment.transactions.map(t => t.blockNumber)),
  };
});
// The bridged market uses the same fixed-size, single-collateral constructor tuple.
const argumentLength = markets[0].args.length - 2;
assert(markets.every(m => m.args.length === argumentLength + 2));
markets.push({
  id: "via", proxy: via.comet, admin: via.transactions.find(t => t.contractName === "ProxyAdmin").address,
  implementation: tx.address, owner: via.upgradeOwner, runtime: tx.runtimeCodeHash,
  args: "0x" + record.input.slice(-argumentLength), base: via.baseToken, first: via.marketBlock,
});

const deployment = JSON.parse(readFileSync(
  new URL("../../vaults/deployments/liteforge-zkltc-vault.json", import.meta.url)
));
assert.equal(deployment.chainId, 4441);
assert.equal(deployment.market.toLowerCase(), markets.find(m => m.id === "zkltc").proxy.toLowerCase());
const vault = {
  id: "vault", proxy: deployment.address, first: deployment.blockNumber,
  runtime: deployment.runtimeCodeHash, market: deployment.market,
};

// Logs identify candidate accounts only. The tests independently check balances
// against market totals and vault shares against the outstanding share supply.
const previous = existsSync(output) ? JSON.parse(readFileSync(output)) : null;
if (previous) {
  const saved = await call("eth_getBlockByNumber", [hex(previous.block), false]);
  assert.equal(previous.hash, saved.hash, "Cached snapshot no longer canonical");
}
const indexed = new Map();
const starts = new Map();
const tracked = [...markets, vault];
let from = Infinity;
for (const m of tracked) {
  const prior = previous && [...previous.markets, previous.vault].find(p => p?.proxy.toLowerCase() === m.proxy.toLowerCase());
  indexed.set(m.proxy.toLowerCase(), new Set(prior?.accounts));
  const start = Math.min(prior ? previous.block : m.first, Number(process.env.SERVICE_LOG_FROM || Infinity));
  starts.set(m.proxy.toLowerCase(), start);
  from = Math.min(from, start);
}
assert(Number.isSafeInteger(from) && from > 0);

// The public node permits 3,000 blocks per query. Skip already indexed ranges.
async function replay(lo, hi) {
  for (let start = lo; start <= hi; start += 24000) {
    const batch = [];
    for (let n = start; n <= hi && n < start + 24000; n += 3000) {
      const end = Math.min(n + 2999, hi);
      const address = [...indexed.keys()].filter(a => starts.get(a) <= end);
      batch.push({
        jsonrpc: "2.0", method: "eth_getLogs", id: n,
        params: [{ address, fromBlock: hex(n), toBlock: hex(end) }],
      });
    }
    const results = await request(batch);
    assert.deepEqual(results.map(r => r.id).sort(), batch.map(q => q.id).sort());
    for (const { result, error } of results) {
      if (error) throw Error(error.message);
      for (const row of result) {
        assert(!row.removed);
        for (const topic of row.topics.slice(1, 3)) {
          if (/^0x0{24}[a-f0-9]{40}$/i.test(topic) && BigInt(topic)) {
            indexed.get(row.address.toLowerCase()).add("0x" + topic.slice(-40).toLowerCase());
          }
        }
      }
    }
    if (start + 24000 <= hi) await sleep(350);
    if ((start - lo) % 480000 === 0 && hi - lo > 480000) console.log("Replaying", start, "to", hi);
  }
}

const through = Number(await call("eth_blockNumber", []));
await replay(from, through);
const anchor = await call("eth_getBlockByNumber", ["latest", false]);
const block = Number(anchor.number);
await replay(through + 1, block);
for (const m of tracked) {
  m.accounts = [...indexed.get(m.proxy.toLowerCase())].sort();
  console.log(m.id, m.accounts.length, "addresses to reconcile");
}
mkdirSync(new URL("../cache/", import.meta.url), { recursive: true });
writeFileSync(output, JSON.stringify({ block, hash: anchor.hash, markets, vault }));
console.log("Anchored at LiteForge block", block);
