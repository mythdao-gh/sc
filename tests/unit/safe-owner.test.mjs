import { readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";
import assert from "node:assert/strict";
import {
  buildCreateSafeCalldata,
  buildSafeSetupInitializer,
  canonicalSafeAddresses,
  predictSafeAddress,
  safeAddressesForChain,
  safeOverridesFromSearch,
} from "../../src/safe-owner.ts";

const here = path.dirname(fileURLToPath(import.meta.url));

/** Canonical v1.4.1 addresses from the safe-deployments registry (regression pins). */
test("canonical Safe v1.4.1 addresses for mainnet", () => {
  const a = canonicalSafeAddresses(1);
  assert.ok(a, "mainnet has canonical Safe deployments");
  assert.equal(a.singleton, "0x41675C099F32341bf84BFc5382aF534df5C7461a");
  assert.equal(a.proxyFactory, "0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67");
  assert.equal(a.fallbackHandler, "0xfd0732Dc9E303f09fCEf3a7388Ad10A83459Ec99");
});

test("canonical addresses null on a chain without deployments; URL overrides fill in", () => {
  assert.equal(canonicalSafeAddresses(31337), null, "anvil has no canonical deployments");
  const patched = safeAddressesForChain(31337, {
    safefactory: "0x00000000000000000000000000000000000000f1",
    safesingleton: "0x00000000000000000000000000000000000000f2",
    safefallback: "0x00000000000000000000000000000000000000f3",
  });
  assert.ok(patched);
  assert.equal(patched.proxyFactory, "0x00000000000000000000000000000000000000f1");
  assert.equal(patched.singleton, "0x00000000000000000000000000000000000000f2");
  assert.equal(patched.fallbackHandler, "0x00000000000000000000000000000000000000f3");
  // malformed overrides never win
  const bad = safeAddressesForChain(31337, { safefactory: "nope" });
  assert.equal(bad, null);
});

test("URL override parsing", () => {
  // all three keys are always present; absent params read as undefined
  assert.deepEqual(safeOverridesFromSearch("?safefactory=0xabc&safesingleton="), {
    safefactory: "0xabc",
    safesingleton: undefined,
    safefallback: undefined,
  });
  assert.deepEqual(safeOverridesFromSearch(""), {
    safefactory: undefined,
    safesingleton: undefined,
    safefallback: undefined,
  });
});

test("setup initializer encodes owners/threshold/fallbackHandler", () => {
  const init = buildSafeSetupInitializer(
    ["0x1111111111111111111111111111111111111111"],
    1,
    "0xfd0732Dc9E303f09fCEf3a7388Ad10A83459Ec99",
  );
  // selector for setup(address[],uint256,address,bytes,address,address,uint256,address);
  // byte-correctness against the real Safe is pinned by the golden-vector test below.
  assert.ok(init.startsWith("0xb63e800d"), `unexpected selector in ${init.slice(0, 10)}`);
});

/**
 * Cross-implementation check against the Solidity suite: safe-tests/SafeOwnership.t.sol
 * exports the exact calldata it issues to a locally-deployed SafeProxyFactory, the
 * factory's proxyCreationCode, and the actually-deployed Safe address. The TS path must
 * produce byte-identical calldata AND predict the same CREATE2 address.
 */
test("TS prediction and calldata match the Solidity golden vector", () => {
  const goldenPath = path.resolve(here, "../../safe-tests/.golden/safe-panel.json");
  let golden;
  try {
    golden = JSON.parse(readFileSync(goldenPath, "utf8"));
  } catch {
    assert.fail("missing golden vector — run: forge test --profile safe --match-test test_golden_vector_for_panel");
  }
  const initializer = buildSafeSetupInitializer([golden.owner], golden.threshold, golden.fallbackHandler);
  assert.equal(initializer, golden.initializer, "setup initializer must match the Solidity encoding");

  const calldata = buildCreateSafeCalldata(golden.singleton, initializer, BigInt(golden.saltNonce));
  assert.equal(calldata, golden.calldata, "createProxyWithNonce calldata must match the Solidity encoding");

  const predicted = predictSafeAddress(
    golden.factory,
    golden.singleton,
    golden.proxyCreationCode,
    initializer,
    BigInt(golden.saltNonce),
  );
  assert.equal(
    predicted.toLowerCase(),
    String(golden.deployedSafe).toLowerCase(),
    "TS prediction must equal the factory's actual CREATE2 result",
  );
});
