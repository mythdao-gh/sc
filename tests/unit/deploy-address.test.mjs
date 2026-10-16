import { readFileSync } from "node:fs";
import test from "node:test";
import assert from "node:assert/strict";
import { encodeAbiParameters, concat } from "viem";
import {
  AUTHORITY_SALT,
  BRIDGE_SALT,
  MODULAR_CORE_SALT,
  NULL_AUTHORITY_SALT,
  buildInitCode,
  deploymentConfigFromSearch,
  predictCreateXAddress,
  saltFromText,
} from "../../src/deploy.ts";
import {
  MODULAR_CORE_CREATION_BYTECODE,
  NULL_AUTHORITY_CREATION_BYTECODE,
  OWNED_AUTHORITY_CREATION_BYTECODE,
  BRIDGE_MODULE_CREATION_BYTECODE,
} from "../../src/generated/modular-bytecode.ts";

const artifact = JSON.parse(readFileSync(new URL("../../out/Token.sol/Token.json", import.meta.url), "utf8"));
const forgeDeployer = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";

test("CreateX address prediction matches the Forge deployment", () => {
  const initCode = buildInitCode(artifact.bytecode.object, forgeDeployer, "Token", "TKN");
  assert.equal(
    predictCreateXAddress(initCode).toLowerCase(),
    "0x412ab4ed6fee7f8151d7ffafdeea97ad1c25c0d2",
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
  authority: "0xC5A6c30c2405E20ad855d0237D70A50bb58d3990",
  nullAuthority: "0xf4B4a24bA0aC265F6C9169C023cE22abACF921Fb",
  core: "0x944AA1d6DA1AB276285eCb76e91c8B7b153a8Eea",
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

  const coreInit = concat([
    MODULAR_CORE_CREATION_BYTECODE,
    encodeAbiParameters(
      [{ type: "address" }, { type: "address" }, { type: "string" }, { type: "string" }],
      [authority, forkDeployer, "Token", "TKN"],
    ),
  ]);
  const core = predictCreateXAddress(coreInit, MODULAR_CORE_SALT);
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
