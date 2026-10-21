import {
  createWalletClient,
  custom,
  http,
  type Account,
  type Address,
  type Chain,
  type EIP1193Provider,
  type PublicClient,
  type WalletClient,
} from "viem";
import { generatePrivateKey, privateKeyToAccount } from "viem/accounts";
import { runPrivateDeploy } from "@gkgo/contract-api/railgun";
import type { FundingSource } from "@gkgo/contract-api/railgun";
import type { ContractCall } from "@gkgo/contract-api";
import { RAILGUN_CHAIN_IDS } from "@gkgo/contract-api/railgun";

/** Chains where private (RAILGUN) execution is offered. Optimism is not covered. */
export function isPrivacySupported(chainId: number | undefined): boolean {
  return chainId !== undefined && RAILGUN_CHAIN_IDS.includes(chainId);
}

export interface EphemeralWallet {
  address: Address;
  account: Account;
  walletClient: WalletClient;
}

/** A freshly generated, never-before-used deployer identity. */
export function createEphemeralWallet(
  chain: Chain,
  transport: EIP1193Provider | string,
): EphemeralWallet {
  const key = generatePrivateKey();
  const account = privateKeyToAccount(key);
  const base = createWalletClient({
    account,
    chain,
    transport: typeof transport === "string" ? http(transport) : custom(transport),
  });
  // The dashboard's flows pass `account` as an ADDRESS (the global signer
  // identity), which viem treats as a JSON-RPC account — the node cannot sign
  // for the ephemeral key. A Proxy pins signing to the local account
  // regardless of the account argument a caller passes.
  const walletClient = new Proxy(base, {
    get(target, prop, receiver) {
      if (prop === "sendTransaction") {
        return (args: Record<string, unknown>) =>
          target.sendTransaction({ ...args, account } as never);
      }
      if (prop === "writeContract") {
        return (args: Record<string, unknown>) =>
          target.writeContract({ ...args, account } as never);
      }
      return Reflect.get(target, prop, receiver);
    },
  });
  return { address: account.address, account, walletClient };
}

export interface PrivateDeploymentOpts {
  funding: FundingSource;
  publicClient: PublicClient;
  ephemeral: EphemeralWallet;
  chain: Chain;
  /** Native gas to unshield into the ephemeral deployer. */
  fundAmount: bigint;
  /**
   * Runs the existing deployment flow with the ephemeral wallet installed as
   * the active signer. Must return once the deployment is complete.
   */
  deploy: (deployer: Address) => Promise<void>;
}

/**
 * Private deployment (plan, section 3): RAILGUN funds an ephemeral EOA, the
 * unchanged deployment flow runs from it, leftover gas is shielded back.
 * Deployment semantics (salts, canonical addresses) are untouched.
 */
export async function deployPrivately(
  opts: PrivateDeploymentOpts,
  onStage: (stage: string, phase: string) => void,
): Promise<void> {
  const { funding, publicClient, ephemeral, chain } = opts;
  // runPrivateDeploy drives fund + sweep; the deploy stage is the dashboard's
  // own flow, so we compose manually around the ephemeral-wallet swap.
  for await (const event of funding.fund(ephemeral.address, opts.fundAmount)) {
    onStage("fund", event.phase);
    if (event.phase === "failed") throw event.error;
  }
  try {
    await opts.deploy(ephemeral.address);
    onStage("deploy", "confirmed");
  } finally {
    // Sweep leftover gas back into the shielded balance (keep a reserve for
    // the sweep transaction's own gas).
    const reserve = 1_000_000_000_000_000n; // 0.001 native
    const balance = await publicClient.getBalance({ address: ephemeral.address }).catch(() => 0n);
    const amount = balance - reserve;
    if (amount > 0n) {
      try {
        const shieldTx = await funding.buildNativeShield(amount, ephemeral.address);
        const hash = await ephemeral.walletClient.sendTransaction({
          account: ephemeral.account,
          chain,
          to: shieldTx.to,
          data: shieldTx.data,
          value: shieldTx.value,
        });
        await publicClient.waitForTransactionReceipt({ hash }).catch(() => undefined);
        onStage("sweep", "confirmed");
      } catch {
        onStage("sweep", "skipped");
      }
    }
  }
}

/** Deployment calls stay contract-shaped; this helper is for future direct use. */
export type { ContractCall };

// Re-export for main.ts so it doesn't reach into the package twice.
export { runPrivateDeploy };

type RailgunFundingHook = () => Promise<FundingSource>;

declare global {
  interface Window {
    /** Test hook: e2e injects a mock funding source here. */
    __contractApiFunding?: RailgunFundingHook;
  }
}

/**
 * Resolve the RAILGUN funding source for a private deployment. The real engine
 * bootstrap (startRailgunEngine + wallet from signature + QuickSync) is wired
 * here; e2e injects a mock via window.__contractApiFunding.
 */
export async function resolveRailgunFunding(_chain: Chain): Promise<FundingSource> {
  if (typeof window !== "undefined" && window.__contractApiFunding) {
    return window.__contractApiFunding();
  }
  // TODO(phase D follow-up): lazy bootstrap of the real engine —
  // startRailgunEngine (level-js db + artifact store), wallet from the
  // connected signer's signature, QuickSync, then RailgunContext over
  // createRailgunSdk. Deferred: needs live POI/broadcaster validation.
  throw new Error(
    "Private deployment needs a RAILGUN session, which this build has not bootstrapped yet (see plans/contract-api.md). Pick Public mode for now.",
  );
}
