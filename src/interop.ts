import { concat, dataLength, toBeHex } from "ethers";
import type { Address, Hex } from "@mythdao/contract-api";

/** Minimal big-endian encoding of a chain id, used as an ERC-7930 chain reference. */
export function chainReference(chainId: number): Hex {
  if (!Number.isSafeInteger(chainId) || chainId <= 0) throw new Error(`Invalid chain id: ${chainId}`);
  let hex = chainId.toString(16);
  if (hex.length % 2 === 1) hex = `0${hex}`;
  return `0x${hex}` as Hex;
}

/**
 * ERC-7930 interoperable address for an EVM chain, matching
 * `InteroperableAddress.formatEvmV1(chainId, address)` in the contract.
 * Omitting the address produces the chain-only form used for link lookups.
 */
export function formatEvmV1(chainId: number, address?: Address): Hex {
  const ref = chainReference(chainId);
  const parts: Hex[] = [
    "0x00010000",
    toBeHex(dataLength(ref), 1) as Hex,
    ref,
    toBeHex(address ? 20 : 0, 1) as Hex,
  ];
  if (address) parts.push(address);
  return concat(parts) as Hex;
}
