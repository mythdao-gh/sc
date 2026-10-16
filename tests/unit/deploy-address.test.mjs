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
  const initCode = buildInitCode(artifact.bytecode.object, forgeDeployer, "GoatCoin", "GOAT");
  assert.equal(
    predictCreateXAddress(initCode).toLowerCase(),
    "0x6b5cea40ef69cc7e2fbdb784b1a7d83f3e5e63c6",
  );
});

test("deployment identity can be configured from URL parameters", () => {
  const config = deploymentConfigFromSearch("?salt=copy-salt&name=Copy%20Token&symbol=COPY");
  assert.deepEqual(config, { salt: "copy-salt", name: "Copy Token", symbol: "COPY" });
  assert.equal(saltFromText(config.salt), saltFromText("copy-salt"));
  assert.notEqual(saltFromText(config.salt), saltFromText("goatcoin"));
});

// Ground truth: the addresses the mainnet-fork broadcast actually deployed to
// (test/DeployModular.fork.t.sol asserts these match on-chain).
const forkDeployer = "0x00000000000000000000000000000000deadbeef";
const forkDeployed = {
  authority: "0x8129120e5279e24c61758fE4E47F92a02F2AF2D3",
  nullAuthority: "0xCC7841EDB7365d463AE6BA5487fE5d6836CF439F",
  core: "0x60e19CA4b9C3B19e8157A20EF5355D70c256BcaD",
  bridge: "0xF42BF9803c33Acb7Ac8071c66f047083c0BF3615",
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
      [authority, forkDeployer, "GoatCoin", "GOAT"],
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
