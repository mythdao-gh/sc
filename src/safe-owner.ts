import type { Address, Hex, ReadProvider } from "@mythdao/contract-api";
import { concat as concatHex, keccak256, zeroPadValue, toBeHex } from "ethers";
import { Interface } from "ethers";
import {
  getSafeSingletonDeployment,
  getProxyFactoryDeployment,
  getCompatibilityFallbackHandlerDeployment,
} from "@safe-global/safe-deployments";

/**
 * Safe-as-owner support for the deploy panel (master plan §6.1 T-1.1).
 *
 * The Safe {Proxy} contracts are never hardcoded here: addresses and ABIs come from
 * @safe-global/safe-deployments (canonical deployments), with the Safe version as
 * configuration (default 1.4.1 — the widest canonical coverage). If a chain lacks a
 * canonical deployment the panel falls back to locally-deployed infrastructure via the
 * `safefactory`/`safesingleton`/`safefallback` URL params (used by the e2e harness and
 * available for private chains).
 */

export const DEFAULT_SAFE_VERSION = "1.4.1";

export type SafeDeploymentAddresses = {
  singleton: Address;
  proxyFactory: Address;
  fallbackHandler: Address;
};

/** Canonical Safe contract addresses for a chain, or null when the chain has none. */
export function canonicalSafeAddresses(
  chainId: number,
  version: string = DEFAULT_SAFE_VERSION,
): SafeDeploymentAddresses | null {
  const common = { version, deploymentType: "canonical" as const };
  const singleton = getSafeSingletonDeployment({ ...common, network: String(chainId) });
  const proxyFactory = getProxyFactoryDeployment({ ...common, network: String(chainId) });
  const fallbackHandler = getCompatibilityFallbackHandlerDeployment({ ...common, network: String(chainId) });
  if (!singleton?.defaultAddress || !proxyFactory?.defaultAddress || !fallbackHandler?.defaultAddress) return null;
  return {
    singleton: singleton.defaultAddress as Address,
    proxyFactory: proxyFactory.defaultAddress as Address,
    fallbackHandler: fallbackHandler.defaultAddress as Address,
  };
}

/** Panel config: canonical where available, URL-param overrides win (e2e/private chains). */
export function safeAddressesForChain(
  chainId: number,
  overrides: { safefactory?: string; safesingleton?: string; safefallback?: string } = {},
  version: string = DEFAULT_SAFE_VERSION,
): SafeDeploymentAddresses | null {
  const canonical = canonicalSafeAddresses(chainId, version);
  const pick = (canonicalAddress: Address | undefined, override?: string): Address | undefined =>
    override && /^0x[0-9a-fA-F]{40}$/.test(override) ? (override as Address) : canonicalAddress;
  const singleton = pick(canonical?.singleton, overrides.safesingleton);
  const proxyFactory = pick(canonical?.proxyFactory, overrides.safefactory);
  const fallbackHandler = pick(canonical?.fallbackHandler, overrides.safefallback);
  if (!singleton || !proxyFactory || !fallbackHandler) return null;
  return { singleton, proxyFactory, fallbackHandler };
}

/** Overrides come from the page URL (?safefactory=0x…&safesingleton=0x…&safefallback=0x…). */
export function safeOverridesFromSearch(search: string): { safefactory?: string; safesingleton?: string; safefallback?: string } {
  const params = new URLSearchParams(search);
  const val = (k: string): string | undefined => params.get(k)?.trim() || undefined;
  return {
    safefactory: val("safefactory"),
    safesingleton: val("safesingleton"),
    safefallback: val("safefallback"),
  };
}

/**
 * Classifies a candidate owner address on-chain:
 * - "eoa": no code — a signer the deployer controls by key.
 * - "safe": contract answering Safe's getOwners/getThreshold (any Safe version).
 * - "contract": code but not a Safe (reject unless the deployer insists it can own).
 * - "zero": the zero address — never valid.
 */
/** Narrow read surface for classification (ethers Provider satisfies it). */
export interface SafeReadClient {
  getCode(address: string): Promise<string>;
  call(tx: { to: string; data: string }): Promise<string>;
}

const OWNERS_IFACE = new Interface(["function getOwners() view returns (address[])"]);
const THRESHOLD_IFACE = new Interface(["function getThreshold() view returns (uint256)"]);

export async function classifyOwnerAddress(
  client: SafeReadClient,
  address: Address,
): Promise<{ kind: "eoa" | "safe" | "contract" | "zero"; owners?: Address[]; threshold?: bigint }> {
  if (/^0x0{40}$/i.test(address)) return { kind: "zero" };
  const code = await client.getCode(address);
  if (!code || code === "0x") return { kind: "eoa" };
  try {
    const owners = OWNERS_IFACE.decodeFunctionResult(
      "getOwners",
      await client.call({ to: address, data: OWNERS_IFACE.encodeFunctionData("getOwners") }),
    )[0] as Address[];
    const threshold = THRESHOLD_IFACE.decodeFunctionResult(
      "getThreshold",
      await client.call({ to: address, data: THRESHOLD_IFACE.encodeFunctionData("getThreshold") }),
    )[0] as bigint;
    return { kind: "safe", owners, threshold };
  } catch {
    return { kind: "contract" };
  }
}

const SAFE_SETUP_IFACE = new Interface([
  "function setup(address[] owners, uint256 threshold, address to, bytes data, address fallbackHandler, address paymentToken, uint256 payment, address paymentReceiver)",
]);

/** Safe.setup(owners, threshold, to, data, fallbackHandler, paymentToken, payment, paymentReceiver). */
export function buildSafeSetupInitializer(
  owners: Address[],
  threshold: number,
  fallbackHandler: Address,
): Hex {
  return SAFE_SETUP_IFACE.encodeFunctionData("setup", [
    owners,
    BigInt(threshold),
    "0x0000000000000000000000000000000000000000", // to — no setup module
    "0x", // data
    fallbackHandler,
    "0x0000000000000000000000000000000000000000", // paymentToken
    0n, // payment
    "0x0000000000000000000000000000000000000000", // paymentReceiver
  ]) as Hex;
}


/** Calldata for SafeProxyFactory.createProxyWithNonce — the panel's "create Safe" transaction. */
const CREATE_PROXY_IFACE = new Interface([
  "function createProxyWithNonce(address _singleton, bytes initializer, uint256 saltNonce) returns (address proxy)",
]);

/** Calldata for SafeProxyFactory.createProxyWithNonce — the panel's "create Safe" transaction. */
export function buildCreateSafeCalldata(singleton: Address, initializer: Hex, saltNonce: bigint): Hex {
  return CREATE_PROXY_IFACE.encodeFunctionData("createProxyWithNonce", [singleton, initializer, saltNonce]) as Hex;
}

/**
 * Predicts the SafeProxy address. Matches SafeProxyFactory 1.4.1 exactly:
 * salt = keccak256(abi.encodePacked(keccak256(initializer), saltNonce));
 * initCode = proxyCreationCode() ++ uint256(uint160(singleton)).
 * `proxyCreationCode` comes from the factory's view call of the same name.
 */
export function predictSafeAddress(
  factory: Address,
  singleton: Address,
  proxyCreationCode: Hex,
  initializer: Hex,
  saltNonce: bigint,
): Address {
  // SafeProxyFactory 1.4.1: salt = keccak256(abi.encodePacked(keccak256(initializer), saltNonce))
    const salt = keccak256(
    concatHex([keccak256(initializer), toBeHex(saltNonce, 32)]),
  );
  // initCode = proxyCreationCode() ++ uint256(uint160(singleton))
    const initCode = concatHex([
      proxyCreationCode,
      zeroPadValue(singleton, 32),
    ]);
    // keccak256(abi.encodePacked(bytes1(0xff), factory, salt, initCodeHash))
  const digest = keccak256(
    concatHex(["0xff", factory, salt, keccak256(initCode)]),
  );
  return (`0x${digest.slice(-40)}` as Address);
}
