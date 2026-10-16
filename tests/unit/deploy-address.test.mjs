import { readFileSync } from "node:fs";
import test from "node:test";
import assert from "node:assert/strict";
import { encodeAbiParameters, concat } from "viem";
import {
  AUTHORITY_SALT,
  implSaltFor,
  predictCreateXCreate3Address,
  proxySaltFor,
  BRIDGE_SALT,
  NULL_AUTHORITY_SALT,
  buildInitCode,
  deploymentConfigFromSearch,
  predictCreateXAddress,
  saltFromText,
} from "../../src/deploy.ts";
import {
  NULL_AUTHORITY_CREATION_BYTECODE,
  OWNED_AUTHORITY_CREATION_BYTECODE,
  BRIDGE_MODULE_CREATION_BYTECODE,
} from "../../src/generated/modular-bytecode.ts";

const artifact = JSON.parse(readFileSync(new URL("../../out/Token.sol/Token.json", import.meta.url), "utf8"));
const forgeDeployer = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";

// The mainnet fork's ChainConfig WETH (matches script/Deploy.s.sol).
const MAINNET_WETH = "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2";

test("CreateX address prediction matches the Forge deployment", () => {
  const proxySalt = proxySaltFor({ salt: "token", name: "Token", symbol: "TKN" }, "token");
  const initCode = buildInitCode(artifact.bytecode.object, forgeDeployer, "Token", "TKN", MAINNET_WETH);
  // The implementation is CREATE2 at the derived impl salt...
  assert.equal(
    predictCreateXAddress(initCode, implSaltFor(proxySalt)).toLowerCase(),
    "0xdfb7c935ba57f7aee0a0bdb044994cd474f28594",
  );
  // ...and the user-facing token address is the CREATE3 bootstrap proxy: salt-only,
  // so it is identical on every chain regardless of per-chain configuration.
  assert.equal(
    predictCreateXCreate3Address(proxySalt).toLowerCase(),
    forkDeployed.legacyProxy.toLowerCase(),
  );
});

test("deployment identity can be configured from URL parameters", () => {
  const config = deploymentConfigFromSearch("?salt=copy-salt&name=Copy%20Token&symbol=COPY");
  assert.deepEqual(config, { salt: "copy-salt", name: "Copy Token", symbol: "COPY" });
  assert.equal(saltFromText(config.salt), saltFromText("copy-salt"));
  assert.notEqual(saltFromText(config.salt), saltFromText("token"));
});

// Ground truth: the addresses the mainnet-fork broadcast actually deployed to
// (test/DeployModular.fork.t.sol asserts these match on-chain).
const forkDeployer = "0x00000000000000000000000000000000deadbeef";
const forkDeployed = {
  legacyProxy: "0xF88ff5943857A7279c1581b6201e07774BDe1533",
  authority: "0x68C3E3B5B497c69e24e01Ae21E2D2357490f647A",
  nullAuthority: "0x1d1f8018EFCF80923A3b06f370B55020d2C6f832",
  core: "0x0f941de8252F62Ad346cC5A4A01f7Dd6AE1e3B5C", // CREATE3 proxy (salt-only)
  bridge: "0x781898Beb958959CFc053Ccc62BEa21c66fd1A64",
};

test("modular topology predictions match the fork broadcast", () => {
  // Multi-tenant authority: bare creation code, one canonical address for everyone.
  const authority = predictCreateXAddress(OWNED_AUTHORITY_CREATION_BYTECODE, AUTHORITY_SALT);
  assert.equal(authority.toLowerCase(), forkDeployed.authority.toLowerCase());

  assert.equal(
    predictCreateXAddress(NULL_AUTHORITY_CREATION_BYTECODE, NULL_AUTHORITY_SALT).toLowerCase(),
    forkDeployed.nullAuthority.toLowerCase(),
  );

  // The core implementation is CREATE2 (config-bound, may differ per chain); the
  // user-facing core is the CREATE3 bootstrap proxy (salt-only, brand-derived).
  const proxySalt = proxySaltFor({ salt: "token", name: "Token", symbol: "TKN" }, "modular-core");
  const core = predictCreateXCreate3Address(proxySalt);
  assert.equal(core.toLowerCase(), forkDeployed.core.toLowerCase());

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
