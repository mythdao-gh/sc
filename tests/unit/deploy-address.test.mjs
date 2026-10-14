import { readFileSync } from "node:fs";
import test from "node:test";
import assert from "node:assert/strict";
import {
  buildInitCode,
  deploymentConfigFromSearch,
  predictCreateXAddress,
  saltFromText,
} from "../../src/deploy.ts";

const artifact = JSON.parse(readFileSync(new URL("../../out/Token.sol/Token.json", import.meta.url), "utf8"));
const forgeDeployer = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";

test("CreateX address prediction matches the Forge deployment", () => {
  const initCode = buildInitCode(artifact.bytecode.object, forgeDeployer, "GoatCoin", "GOAT");
  assert.equal(
    predictCreateXAddress(initCode).toLowerCase(),
    "0xc85de16327350425952b690beb5d1adfa42e8923",
  );
});

test("deployment identity can be configured from URL parameters", () => {
  const config = deploymentConfigFromSearch("?salt=copy-salt&name=Copy%20Token&symbol=COPY");
  assert.deepEqual(config, { salt: "copy-salt", name: "Copy Token", symbol: "COPY" });
  assert.equal(saltFromText(config.salt), saltFromText("copy-salt"));
  assert.notEqual(saltFromText(config.salt), saltFromText("goatcoin"));
});
