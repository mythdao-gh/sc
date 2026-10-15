import { getAddress, isAddress, type Address, type Chain } from "viem";
import { anvil, arbitrum, base, mainnet, optimism } from "viem/chains";

const configuredAddress = (
  import.meta.env.VITE_TOKEN_ADDRESS ?? import.meta.env.VITE_CONTRACT_ADDRESS ?? ""
).trim();

/**
 * Vite replaces VITE_* values during the build. There is deliberately no
 * address input in the UI: changing the target contract is a build/deploy
 * configuration change, not a runtime user choice.
 */
export const CONTRACT_ADDRESS: Address | undefined =
  isAddress(configuredAddress) && configuredAddress !== "0x0000000000000000000000000000000000000000"
    ? getAddress(configuredAddress)
    : undefined;

/** AxelarGasService is deployed at this address on every supported chain
 * (axelar-chains-config/info/mainnet.json); VITE_GAS_SERVICE_ADDRESS overrides it for tests. */
const configuredGasService = (import.meta.env.VITE_GAS_SERVICE_ADDRESS ?? "").trim();
export const GAS_SERVICE_ADDRESS: Address = isAddress(configuredGasService)
  ? getAddress(configuredGasService)
  : "0x2d5d7d31F671F86C782533cc367F14109a082712";

/** Relay's public quote API. Override for a local/mock relay in browser tests. */
const configuredRelayApi = (import.meta.env.VITE_RELAY_API_URL ?? "").trim();
export const RELAY_API_URL = /^https?:\/\//i.test(configuredRelayApi)
  ? configuredRelayApi.replace(/\/$/, "")
  : "https://api.relay.link";
/** Relay API keys are public client credentials; use the provider's restrictions/rate limits. */
export const RELAY_API_KEY = (import.meta.env.VITE_RELAY_API_KEY ?? "").trim();

/** These are the networks used by script/Deploy.s.sol. The CreateX salt and
 * constructor arguments make CONTRACT_ADDRESS identical on each one. */
export const DEPLOYED_CHAINS = [mainnet, optimism, arbitrum, base] as const;
const configurableChains = [...DEPLOYED_CHAINS, anvil];
const chainById = new Map<number, Chain>(configurableChains.map((chain) => [chain.id, chain]));

function parsePositiveInteger(value: string | undefined): number | undefined {
  if (!value?.trim()) return undefined;
  const parsed = Number(value.trim());
  return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : undefined;
}

function parseChainIds(value: string | undefined): number[] {
  if (!value?.trim()) return [];
  return [...new Set(value.split(",").map((item) => parsePositiveInteger(item)).filter((id): id is number => id !== undefined))];
}

const configuredChainIds = parseChainIds(import.meta.env.VITE_CHAIN_IDS);
const configuredChains = configuredChainIds
  .map((id) => chainById.get(id))
  .filter((chain): chain is Chain => chain !== undefined);

/**
 * By default, include every chain that the deploy script targets. VITE_CHAIN_IDS
 * can narrow that set (and can select the local Anvil chain for tests), but
 * cannot accidentally add an unknown network.
 */
export const SUPPORTED_CHAINS: readonly Chain[] = configuredChains.length > 0 ? configuredChains : DEPLOYED_CHAINS;

const configuredDefaultChainId = parsePositiveInteger(
  import.meta.env.VITE_DEFAULT_CHAIN_ID ?? import.meta.env.VITE_CHAIN_ID,
);

export const DEFAULT_CHAIN_ID =
  configuredDefaultChainId && SUPPORTED_CHAINS.some((chain) => chain.id === configuredDefaultChainId)
    ? configuredDefaultChainId
    : SUPPORTED_CHAINS[0]?.id ?? mainnet.id;

function validRpcUrl(value: string | undefined): string | undefined {
  const trimmed = value?.trim() ?? "";
  return /^https?:\/\//i.test(trimmed) ? trimmed : undefined;
}

const rpcOverrides: Partial<Record<number, string>> = {
  [mainnet.id]: validRpcUrl(import.meta.env.VITE_RPC_URL_MAINNET),
  [optimism.id]: validRpcUrl(import.meta.env.VITE_RPC_URL_OPTIMISM),
  [arbitrum.id]: validRpcUrl(import.meta.env.VITE_RPC_URL_ARBITRUM),
  [base.id]: validRpcUrl(import.meta.env.VITE_RPC_URL_BASE),
  [anvil.id]: validRpcUrl(import.meta.env.VITE_RPC_URL_ANVIL),
};

// Keep the original single-RPC setting useful as an override for the default chain.
const legacyRpcUrl = validRpcUrl(import.meta.env.VITE_RPC_URL);
if (legacyRpcUrl && !rpcOverrides[DEFAULT_CHAIN_ID]) rpcOverrides[DEFAULT_CHAIN_ID] = legacyRpcUrl;

export function getSupportedChain(chainId: number | undefined): Chain | undefined {
  if (chainId === undefined) return undefined;
  return SUPPORTED_CHAINS.find((chain) => chain.id === chainId);
}

export function getRpcUrl(chainId: number): string | undefined {
  const chain = getSupportedChain(chainId);
  return rpcOverrides[chainId] ?? chain?.rpcUrls.default.http[0];
}

export const SHORT_ADDRESS_LENGTH = 6;

export function shortenAddress(address: string, chars = SHORT_ADDRESS_LENGTH): string {
  if (address.length <= chars * 2 + 2) return address;
  return `${address.slice(0, chars + 2)}…${address.slice(-chars)}`;
}
