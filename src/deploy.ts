import {
  concat,
  encodeAbiParameters,
  keccak256,
  stringToBytes,
  type Address,
  type Hex,
} from "viem";

/** CreateX is deployed at this address on all target networks. */
export const CREATEX_ADDRESS: Address = "0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed";

/** Default values match script/Deploy.s.sol and the original dashboard deployment. */
export const DEFAULT_TOKEN_SALT = "goatcoin";
export const DEFAULT_TOKEN_NAME = "GoatCoin";
export const DEFAULT_TOKEN_SYMBOL = "GOAT";

export function saltFromText(value: string): Hex {
  const trimmed = value.trim();
  if (!trimmed) throw new Error("Salt must not be empty.");
  if (/^0x[0-9a-fA-F]{64}$/.test(trimmed)) {
    // SAFETY: the regex above proves this is a 32-byte 0x-prefixed hex value.
    return trimmed as Hex;
  }
  return keccak256(stringToBytes(trimmed));
}

export const DEPLOY_SALT: Hex = saltFromText(DEFAULT_TOKEN_SALT);

/** Salts for the modular topology; shared with script/DeployModular.s.sol. */
export const MODULAR_CORE_SALT: Hex = saltFromText("goatcoin-modular-core");
export const AUTHORITY_SALT: Hex = saltFromText("goatcoin-authority");
export const NULL_AUTHORITY_SALT: Hex = saltFromText("goatcoin-null-authority");
export const BRIDGE_SALT: Hex = saltFromText("goatcoin-bridge");
export const ADAPTER_SALT: Hex = saltFromText("goatcoin-axelar-adapter");

export type DeploymentUrlConfig = {
  salt: string;
  name: string;
  symbol: string;
};

export function deploymentConfigFromSearch(search: string): DeploymentUrlConfig {
  const params = new URLSearchParams(search);
  return {
    salt: params.get("salt")?.trim() || DEFAULT_TOKEN_SALT,
    name: params.get("name")?.trim() || DEFAULT_TOKEN_NAME,
    symbol: params.get("symbol")?.trim() || DEFAULT_TOKEN_SYMBOL,
  };
}

export function buildInitCode(creationBytecode: Hex, owner: Address, name: string, symbol: string): Hex {
  return concat([
    creationBytecode,
    encodeAbiParameters(
      [{ type: "address" }, { type: "string" }, { type: "string" }],
      [owner, name, symbol],
    ),
  ]);
}

/**
 * Predicts the CreateX deployCreate2 address. Verified against the deployed contract:
 * CreateX guards caller-supplied "random" salts as keccak256(salt) (its own
 * computeCreate2Address omits this guard — see test/CreateX.fork.t.sol).
 */
export function predictCreateXAddress(initCode: Hex, salt: Hex = DEPLOY_SALT): Address {
  const guardedSalt = keccak256(encodeAbiParameters([{ type: "bytes32" }], [salt]));
  const digest = keccak256(
    concat(["0xff", CREATEX_ADDRESS, guardedSalt, keccak256(initCode)]),
  );
  return `0x${digest.slice(-40)}` as Address;
}
