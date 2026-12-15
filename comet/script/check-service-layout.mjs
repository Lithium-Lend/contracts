import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createHash } from "node:crypto";

const read = file => readFileSync(new URL("../" + file, import.meta.url), "utf8").replaceAll("\r\n", "\n");
const build = JSON.parse(read("deployments/liteforge-cap-upgrade-build.json"));
const artifact = name => JSON.parse(read("out/" + name + ".sol/" + name + ".json"));

// Compare nested members and mapping keys/values too. Compiler AST IDs are build-dependent.
function layout(artifact) {
  const { storage, types } = artifact.storageLayout;
  const entry = ({ label, offset, slot, type }) => ({ label, offset, slot, type: shape(type) });
  function shape(id) {
    const { label, encoding, numberOfBytes, key, value, base, members } = types[id];
    return { label, encoding, numberOfBytes,
      key: key && shape(key), value: value && shape(value), base: base && shape(base),
      members: members?.map(entry) };
  }
  return storage.map(entry);
}

const extension = artifact("CometExt");
for (const [previous, candidate, slot] of [
  ["LithiumComet", "LithiumStableService", "9"],
  ["LithiumUSDTComet", "LithiumStableService", "9"],
  ["LithiumNativeBaseComet", "LithiumNativeService", "10"],
]) {
  const path = "src/" + previous + ".sol";
  assert.equal(createHash("sha256").update(read(path)).digest("hex"), build.sourceSha256[path]);
  const original = artifact(previous);
  const next = artifact(candidate);
  const oldLayout = layout(original);
  const newLayout = layout(next);
  const record = build.checks.find(c => c.contract === previous);
  assert.equal(oldLayout.length, record.storageEntries);
  assert.equal((original.deployedBytecode.object.length - 2) / 2, record.runtimeBytes);
  assert.deepEqual(newLayout.slice(0, oldLayout.length), oldLayout);
  assert.equal(newLayout.length, oldLayout.length + 1);
  assert.equal(newLayout.at(-1).label, "controls");
  assert.equal(newLayout.at(-1).slot, slot);
  assert.equal(newLayout.at(-1).offset, 0);
  assert.deepEqual(newLayout.at(-1).type.members.map(m => [m.label, m.offset, m.type.label]),
    [["paused", 0, "uint16"], ["deactivated", 2, "bool"]]);
  for (const [signature, selector] of Object.entries(original.methodIdentifiers)) {
    assert.equal(next.methodIdentifiers[signature], selector, "Missing " + signature);
  }
  const selectors = new Map();
  for (const contract of [next, extension]) {
    for (const [signature, selector] of Object.entries(contract.methodIdentifiers)) {
      if (selectors.has(selector)) assert.equal(selectors.get(selector), signature, "Selector collision");
      selectors.set(selector, signature);
    }
  }
  const size = (next.deployedBytecode.object.length - 2) / 2;
  assert(size > 0 && size <= 24576);
  console.log(previous, "->", candidate, oldLayout.length, "fields preserved, controls at", slot, "runtime bytes", size);
}
