import { readFileSync } from "node:fs";
import test from "node:test";
import assert from "node:assert/strict";
import { encodeAbiParameters, concat } from "viem";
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
  legacyProxy: "0xcA2AE4e4bf7e0C4884ce392Cadc9fc0EA63AbbaB",
  legacyImpl: "0x52B77A099e56609F12a87b99628d6aD1d79bba0e",
  coreProxy: "0x59B51DFaba11F38bB3fD4cB7A8Bd5754696feF53",
  coreImpl: "0x4Bf28cFFDca7c8CcD847C65e393e1AbceF84e402",
  authority: "0x68C3E3B5B497c69e24e01Ae21E2D2357490f647A",
  nullAuthority: "0x1d1f8018EFCF80923A3b06f370B55020d2C6f832",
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
