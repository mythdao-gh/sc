import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { Wallet } from "ethers";
import { AbiCoder, getCreateAddress, Interface, keccak256, ParamType, verifyMessage, getBytes } from "ethers";
const encodeAbiParameters = (types, values) => AbiCoder.defaultAbiCoder().encode(types.map((t) => (typeof t === "string" ? t : ParamType.from(t))), values);
import { buildPrivateDeployBatch } from "../../src/private-batch.ts";
import { primedForwarderAbi } from "../../src/abi.ts";

// A publicClient stub: nothing deployed (all getCode return 0x).
const stubClient = { getCode: async () => "0x" };

const OPTS = {
  name: "Token",
  symbol: "TKN",
  salt: "token",
  owner: "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266",
  weth: "0x0000000000000000000000000000000000000000",
  topology: "legacy",
  publicClient: stubClient,
};

describe("buildPrivateDeployBatch", () => {
  it("builds [deployCreate2, prime(sig)] with precomputed addresses", async () => {
    const deployerKey = Wallet.createRandom().privateKey;
    const deployer = new Wallet(deployerKey).address;
    const batch = await buildPrivateDeployBatch({ ...OPTS, deployerKey });

    assert.equal(batch.calls.length, 2, "proxy deploy + prime");
    // The implementation is CREATE(proxy, nonce 1).
    assert.equal(
      batch.implAddress.toLowerCase(),
      getCreateAddress({ from: batch.proxyAddress, nonce: 1n }).toLowerCase(),
    );
    // The proxy address binds the one-time deployer key (baked into initcode).
    const again = await buildPrivateDeployBatch({ ...OPTS, deployerKey });
    assert.equal(again.proxyAddress, batch.proxyAddress, "deterministic for the same key");
    const other = await buildPrivateDeployBatch({ ...OPTS, deployerKey: Wallet.createRandom().privateKey });
    assert.notEqual(other.proxyAddress, batch.proxyAddress, "a different key moves the address");
  });

  it("signs the exact (proxy, code, config) payload the contract verifies", async () => {
    const deployerKey = Wallet.createRandom().privateKey;
    const deployer = new Wallet(deployerKey).address;
    const batch = await buildPrivateDeployBatch({ ...OPTS, deployerKey });

    const primeCall = batch.calls.at(-1);
    assert.equal(primeCall.to, batch.proxyAddress);
    // Decode the prime args: creationCode, config, signature.
    const decoded = new Interface(primedForwarderAbi).parseTransaction({ data: primeCall.data });
    const [creationCode, config, signature] = decoded.args;

    const payloadHash = keccak256(
      encodeAbiParameters(
        [{ type: "address" }, { type: "bytes32" }, { type: "bytes32" }],
        [batch.proxyAddress, keccak256(creationCode), keccak256(config)],
      ),
    );
    const recovered = verifyMessage(getBytes(payloadHash), signature);
    assert.equal(recovered.toLowerCase(), deployer.toLowerCase(), "signature recovers the deployer key");
  });

  it("skips the proxy deploy when the proxy already exists (idempotent)", async () => {
    const deployerKey = Wallet.createRandom().privateKey;
    const first = await buildPrivateDeployBatch({ ...OPTS, deployerKey });
    const existingClient = {
      getCode: async (address) =>
        address.toLowerCase() === first.proxyAddress.toLowerCase() ? "0x1234" : "0x",
    };
    const second = await buildPrivateDeployBatch({ ...OPTS, deployerKey, publicClient: existingClient });
    assert.equal(second.calls.length, 1, "only the prime call remains");
    assert.equal(second.calls[0].to, first.proxyAddress);
  });

  it("modular topology includes the shared authority deploy when missing", async () => {
    const deployerKey = Wallet.createRandom().privateKey;
    const batch = await buildPrivateDeployBatch({
      ...OPTS,
      topology: "modular",
      deployerKey,
    });
    assert.equal(batch.calls.length, 3, "authority deploy + proxy deploy + prime");
    // With the authority already deployed, only two calls remain.
    const authority = "0x25dD7f69d37103E80196232fC71d0eAa3efA9EfE";
    const withAuthority = await buildPrivateDeployBatch({
      ...OPTS,
      topology: "modular",
      deployerKey,
      publicClient: {
        getCode: async (address) => (address.toLowerCase() === authority.toLowerCase() ? "0x1234" : "0x"),
      },
    });
    assert.equal(withAuthority.calls.length, 2);
  });
});
