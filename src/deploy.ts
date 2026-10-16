import {
  concat,
  encodeAbiParameters,
  getCreate2Address,
  getCreateAddress,
  keccak256,
  stringToBytes,
  stringToHex,
  zeroAddress,
  type Address,
  type Hex,
} from "viem";

/** CreateX is deployed at this address on all target networks. */
export const CREATEX_ADDRESS: Address = "0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed";

/** Default values match script/Deploy.s.sol and the original dashboard deployment. */
export const DEFAULT_TOKEN_SALT = "token";
export const DEFAULT_TOKEN_NAME = "Token";
export const DEFAULT_TOKEN_SYMBOL = "TKN";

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
export const MODULAR_CORE_SALT: Hex = saltFromText("modular-core");
export const AUTHORITY_SALT: Hex = saltFromText("modular-authority");
export const NULL_AUTHORITY_SALT: Hex = saltFromText("modular-null-authority");
export const BRIDGE_SALT: Hex = saltFromText("modular-bridge");
export const ADAPTER_SALT: Hex = saltFromText("modular-axelar-adapter");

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

export function buildInitCode(creationBytecode: Hex, owner: Address, name: string, symbol: string, weth: Address): Hex {
  return concat([
    creationBytecode,
    encodeAbiParameters(
      [{ type: "address" }, { type: "string" }, { type: "string" }, { type: "address" }],
      [owner, name, symbol, weth],
    ),
  ]);
}

/** Canonical per-chain WETH (matches script/Deploy.s.sol ChainConfig). */
export const WETH_BY_CHAIN: Record<number, Address> = {
  1: "0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2",
  10: "0x4200000000000000000000000000000000000006",
  42161: "0x82aF49447D8a07e3bd95BD0d56f35241523fBab1",
  8453: "0x4200000000000000000000000000000000000006",
};

/** WETH for transparent ETH deposits: env override (tests) or the canonical address. */
export function wethForChain(chainId: number): Address {
  const override = import.meta.env.VITE_WETH_ADDRESS as Address | undefined;
  return override ?? WETH_BY_CHAIN[chainId] ?? zeroAddress;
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

/** CreateX's CREATE3 inner deployer initcode hash (see CreateX.computeCreate3Address). */
export const CREATE3_DEPLOYER_INITCODE_HASH: Hex =
  "0x21c35dbe1b344a2488cf3321d6ce542f8e9f305544ff09e4993a62319a497c1f";

/**
 * Predicts the CreateX deployCreate3 address: salt-only (initcode-independent), so a
 * bootstrap proxy address is stable across chains regardless of its configuration.
 * Verified against the real CreateX in test/CreateX.fork.t.sol.
 */
export function predictCreateXCreate3Address(salt: Hex): Address {
  const guardedSalt = keccak256(encodeAbiParameters([{ type: "bytes32" }], [salt]));
  const proxyDeployer = getCreate2Address({
    from: CREATEX_ADDRESS,
    salt: guardedSalt,
    bytecodeHash: CREATE3_DEPLOYER_INITCODE_HASH,
  });
  return getCreateAddress({ from: proxyDeployer, nonce: 1n });
}

/**
 * The user-facing proxy salt derives from the brand only, so per-chain configuration
 * (WETH, authority data) never perturbs the address. An explicit custom salt wins.
 */
export function proxySaltFor(config: { salt: string; name: string; symbol: string }, prefix: string): Hex {
  if (config.salt !== DEFAULT_TOKEN_SALT) return saltFromText(config.salt);
  return keccak256(stringToHex(`${prefix}:${config.name}:${config.symbol}`));
}

/** The implementation's CREATE2 salt, derived from the proxy salt. */
export function implSaltFor(proxySalt: Hex): Hex {
  return keccak256(concat([proxySalt, stringToHex(":impl")]));
}
