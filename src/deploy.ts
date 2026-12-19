import { AbiCoder, concat, getCreate2Address, getCreateAddress, keccak256, toUtf8Bytes, hexlify, ZeroAddress } from "ethers";
import type { Address, Hex } from "@mythdao/contract-api";

const coder = AbiCoder.defaultAbiCoder();
const encodeAbiParameters = (types: readonly { type: string }[], values: unknown[]): Hex =>
  coder.encode(types.map((t) => t.type), values) as Hex;
const zeroAddress = ZeroAddress as Address;
const stringToBytes = toUtf8Bytes;
const stringToHex = (v: string): Hex => hexlify(toUtf8Bytes(v)) as Hex;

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
  return keccak256(stringToBytes(trimmed)) as Hex;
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
 perChain?: boolean;
};

export function deploymentConfigFromSearch(search: string): DeploymentUrlConfig {
  const params = new URLSearchParams(search);
  return {
    salt: params.get("salt")?.trim() || DEFAULT_TOKEN_SALT,
    name: params.get("name")?.trim() || DEFAULT_TOKEN_NAME,
    symbol: params.get("symbol")?.trim() || DEFAULT_TOKEN_SYMBOL,
    perChain: params.get("perchain") === "1" || params.get("perchain") === "true",
  };
}

export function buildInitCode(creationBytecode: Hex, owner: Address, name: string, symbol: string, weth: Address): Hex {
  return concat([
    creationBytecode,
    encodeAbiParameters(
      [{ type: "address" }, { type: "string" }, { type: "string" }, { type: "address" }],
      [owner, name, symbol, weth],
    ),
  ]) as Hex;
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

/**
 * The user-facing proxy salt derives from the brand only, so per-chain configuration
 * (WETH, authority data) never perturbs the address. An explicit custom salt wins.
 * Matches proxySaltFor in script/Deploy.s.sol and script/DeployModular.s.sol.
 */
export function proxySaltFor(config: { salt: string; name: string; symbol: string }, prefix: string): Hex {
  if (config.salt !== DEFAULT_TOKEN_SALT) return saltFromText(config.salt);
  return keccak256(stringToHex(`${prefix}:${config.name}:${config.symbol}`)) as Hex;
}

/** The implementation a primed forwarder creates: CREATE(proxy, nonce 1). */
export function primedImplementationAddress(proxy: Address): Address {
  return getCreateAddress({ from: proxy, nonce: 1n }) as Address;
}
