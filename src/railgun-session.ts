/**
 * COMPAT SHIM — the canonical implementation is contract-api's host-railgun.ts
 * (this file was its origin; code sharing keeps one implementation). The ethers
 * conversion lives there; this module only adapts names for sc's callers.
 */
import type { EIP1193Provider } from "@gkgo/contract-api/src/host-railgun.ts";
import {
  bootstrapRailgunFunding as hostBootstrapFunding,
  bootstrapRailgunSession as hostBootstrapSession,
  calculateBroadcasterFee,
  type RailgunHost,
  type RailgunSession,
} from "@gkgo/contract-api/src/host-railgun.ts";

export { calculateBroadcasterFee };
export type { RailgunSession };

export interface RailgunBootstrapOpts {
  chain: { id: number };
  rpcUrl: string;
  /** The connected wallet's raw EIP-1193 provider. */
  provider: EIP1193Provider;
  account: `0x${string}`;
  feeTokenAddress?: `0x${string}`;
  onStatus?: (message: string) => void;
}

function toHost(opts: RailgunBootstrapOpts): RailgunHost {
  return {
    chainId: opts.chain.id,
    rpcUrl: opts.rpcUrl,
    provider: opts.provider,
    account: opts.account,
    feeTokenAddress: opts.feeTokenAddress,
    onStatus: opts.onStatus,
  };
}

export async function bootstrapRailgunSession(opts: RailgunBootstrapOpts): Promise<RailgunSession> {
  return hostBootstrapSession(toHost(opts));
}

export async function bootstrapRailgunFunding(opts: RailgunBootstrapOpts) {
  return hostBootstrapFunding(toHost(opts));
}
