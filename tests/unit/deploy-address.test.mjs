import { readFileSync } from "node:fs";
import test from "node:test";
import assert from "node:assert/strict";
import { AbiCoder, concat, ParamType } from "ethers";
const encodeAbiParameters = (types, values) => AbiCoder.defaultAbiCoder().encode(types.map((t) => (typeof t === "string" ? t : ParamType.from(t))), values);
import {
  AUTHORITY_SALT,
  BRIDGE_SALT,
  NULL_AUTHORITY_SALT,
  deploymentConfigFromSearch,
  predictCreateXAddress,
  primedImplementationAddress,
  proxySaltFor,
  saltFromText,
} from "../../src/deploy.ts";
import {
  NULL_AUTHORITY_CREATION_BYTECODE,
  OWNED_AUTHORITY_CREATION_BYTECODE,
  BRIDGE_MODULE_CREATION_BYTECODE,
  PRIMED_FORWARDER_CREATION_BYTECODE,
} from "../../src/generated/modular-bytecode.ts";

const forgeDeployer = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";

function proxyInitCode(deployer) {
  return concat([
    PRIMED_FORWARDER_CREATION_BYTECODE,
    encodeAbiParameters([{ type: "address" }], [deployer]),
  ]);
}

// Ground truth: the addresses the mainnet-fork broadcasts actually deployed to
// (test/CreateX.fork.t.sol and test/DeployModular.fork.t.sol assert these on-chain).
// The primed forwarder is vanilla CREATE2 with constant initcode (per deployer), so
// these addresses are identical on every chain regardless of per-chain configuration
// (WETH, brand defaults). Implementations are CREATE(proxy, nonce 1).
const forkDeployed = {
  legacyProxy: "0x7d4b2EfFaad59DfB5D8c984253deeaC6DA8B79C7",
  legacyImpl: "0x895F713F4a21CB488859f2e1941ecF01f78B84f9",
  coreProxy: "0xA28818f4B0FAf7d8bd4c9c83Eb00c2931773a0cD",
  coreImpl: "0x6C0711276dDd8831600566db460Cc4cc309724B7",
  authority: "0x25dD7f69d37103E80196232fC71d0eAa3efA9EfE",
  nullAuthority: "0xCB1f49147b1C5930C4c078606B47CC89EF703531",
  bridge: "0x781898Beb958959CFc053Ccc62BEa21c66fd1A64",
};

test("primed-forwarder predictions match the fork deployment (legacy)", () => {
  const proxySalt = proxySaltFor({ salt: "token", name: "Token", symbol: "TKN" }, "token");
  const proxy = predictCreateXAddress(proxyInitCode(forgeDeployer), proxySalt);
  assert.equal(proxy.toLowerCase(), forkDeployed.legacyProxy.toLowerCase());
  assert.equal(
    primedImplementationAddress(proxy).toLowerCase(),
    forkDeployed.legacyImpl.toLowerCase(),
  );
});

test("deployment identity can be configured from URL parameters", () => {
  const config = deploymentConfigFromSearch("?salt=copy-salt&name=Copy%20Token&symbol=COPY");
  assert.deepEqual(config, { salt: "copy-salt", name: "Copy Token", symbol: "COPY", perChain: false });
  assert.equal(saltFromText(config.salt), saltFromText("copy-salt"));
  assert.notEqual(saltFromText(config.salt), saltFromText("token"));
});

test("modular topology predictions match the fork broadcast", () => {
  const forkDeployer = "0x00000000000000000000000000000000deadbeef";

  // Multi-tenant authority: bare creation code, one canonical address for everyone.
  const authority = predictCreateXAddress(OWNED_AUTHORITY_CREATION_BYTECODE, AUTHORITY_SALT);
  assert.equal(authority.toLowerCase(), forkDeployed.authority.toLowerCase());

  assert.equal(
    predictCreateXAddress(NULL_AUTHORITY_CREATION_BYTECODE, NULL_AUTHORITY_SALT).toLowerCase(),
    forkDeployed.nullAuthority.toLowerCase(),
  );

  // The user-facing core is the primed forwarder (CREATE2, brand-derived salt); its
  // implementation is CREATE(proxy, 1).
  const proxySalt = proxySaltFor({ salt: "token", name: "Token", symbol: "TKN" }, "modular-core");
  const proxy = predictCreateXAddress(proxyInitCode(forkDeployer), proxySalt);
  assert.equal(proxy.toLowerCase(), forkDeployed.coreProxy.toLowerCase());
  assert.equal(
    primedImplementationAddress(proxy).toLowerCase(),
    forkDeployed.coreImpl.toLowerCase(),
  );

  // Multi-tenant bridge: constructor takes the operator and an empty link set.
  const bridgeInit = concat([
    BRIDGE_MODULE_CREATION_BYTECODE,
    encodeAbiParameters(
      [
        { type: "address" },
        {
          type: "tuple[]",
          components: [
            { name: "gateway", type: "address" },
            { name: "counterpart", type: "bytes" },
          ],
        },
      ],
      [forkDeployer, []],
    ),
  ]);
  assert.equal(
    predictCreateXAddress(bridgeInit, BRIDGE_SALT).toLowerCase(),
    forkDeployed.bridge.toLowerCase(),
  );
});
