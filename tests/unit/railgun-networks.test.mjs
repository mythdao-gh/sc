import test from "node:test";
import assert from "node:assert/strict";
import { RAILGUN_CHAIN_IDS, chainIdForNetwork, networkNameForChain } from "../../packages/contract-api/src/railgun/networks.ts";

test("RAILGUN chains: Ethereum, BNB, Polygon, Arbitrum, Base (+Hardhat for tests)", () => {
  assert.deepEqual([...RAILGUN_CHAIN_IDS].sort((a, b) => a - b), [1, 56, 137, 8453, 31337, 42161]);
});

test("network names resolve through shared-models", () => {
  assert.equal(networkNameForChain(1), "Ethereum");
  assert.equal(networkNameForChain(56), "BNB_Chain");
  assert.equal(networkNameForChain(137), "Polygon");
  assert.equal(networkNameForChain(42161), "Arbitrum");
  assert.equal(networkNameForChain(8453), "Base");
  assert.equal(networkNameForChain(10), undefined, "Optimism has no RAILGUN deployment");
});

test("chainIdForNetwork round-trips", () => {
  assert.equal(chainIdForNetwork("Polygon"), 137);
  assert.equal(chainIdForNetwork("BNB_Chain"), 56);
});
