import { JsonRpcProvider, Wallet, type HDNodeWallet, type Signer } from "ethers";
import type { Address, Hex, ReadProvider } from "@mythdao/contract-api";
import type { EIP1193Provider } from "@mythdao/contract-api/host-railgun";

/** Minimal chain handle (id is all the privacy flow needs). */
export interface Chain {
  id: number;
  name?: string;
}
type PublicClient = ReadProvider & { getBalance?(address: string): Promise<bigint> };
import { runPrivateDeploy } from "@mythdao/contract-api/railgun";
import type { FundingSource } from "@mythdao/contract-api/railgun";
import type { ContractCall } from "@mythdao/contract-api";
import { RAILGUN_CHAIN_IDS } from "@mythdao/contract-api/railgun";

/** Chains where private (RAILGUN) execution is offered. Optimism is not covered. */
export function isPrivacySupported(chainId: number | undefined): boolean {
  return chainId !== undefined && RAILGUN_CHAIN_IDS.includes(chainId);
}

export interface EphemeralWallet {
  address: Address;
  /** Self-signing ethers wallet (an ephemeral EOA signs locally by construction). */
  wallet: Wallet | HDNodeWallet;
  /** Back-compat shim: sendTransaction({to,data,value}) from the ephemeral key. */
  walletClient: {
    sendTransaction(tx: { to: Address; data: Hex; value?: bigint }): Promise<Hex>;
  };
}

/** A freshly generated, never-before-used deployer identity. */
export function createEphemeralWallet(
  chain: Chain,
  transport: EIP1193Provider | string,
): EphemeralWallet {
  const provider = typeof transport === "string" ? new JsonRpcProvider(transport, chain.id) : null;
  const wallet = Wallet.createRandom(provider);
  return {
    address: wallet.address as Address,
    wallet,
    walletClient: {
      sendTransaction: async (tx) => (await wallet.sendTransaction(tx)).hash as Hex,
    },
  };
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
    const balance = await (publicClient.getBalance?.(ephemeral.address) ?? Promise.resolve(0n)).catch(() => 0n);
    const amount = balance - reserve;
    if (amount > 0n) {
      try {
        const shieldTx = await funding.buildNativeShield(amount, ephemeral.address);
        const hash = await ephemeral.walletClient.sendTransaction({
          to: shieldTx.to,
          data: shieldTx.data,
          value: shieldTx.value,
        });
        await publicClient.waitForTransaction(hash).catch(() => undefined);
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

export interface RailgunFundingDeps {
  rpcUrl: string;
  /** The connected wallet's raw EIP-1193 provider (signs the derivation). */
  provider: EIP1193Provider;
  account: Address;
  /** ERC-20 the broadcaster fee is paid in (the chain's wrapped base token). When
   *  absent, funding falls back to a self-signed submission (the visible-link caveat). */
  feeTokenAddress?: Address;
  onStatus?: (message: string) => void;
}

/**
 * Resolve the RAILGUN funding source for a private deployment: the e2e mock
 * hook wins when present, otherwise the real engine bootstrap in
 * railgun-session.ts (lazy — the zk stack only loads on first use).
 */
export async function resolveRailgunFunding(
  chain: Chain,
  deps: RailgunFundingDeps,
): Promise<FundingSource> {
  if (typeof window !== "undefined" && window.__contractApiFunding) {
    return window.__contractApiFunding();
  }
  const { bootstrapRailgunFunding } = await import("./railgun-session");
  return bootstrapRailgunFunding({ chain, ...deps });
}

declare global {
  interface Window {
    /** Test hook: e2e injects a funding stand-in here. */
    __contractApiFunding?: () => Promise<import("@mythdao/contract-api/railgun").FundingSource>;
  }
}

// --- Fully-private batch execution (Phase F) ---

type RailgunExecutorHook = (calls: ContractCall[]) => Promise<`0x${string}`[]>;

declare global {
  interface Window {
    /** Test hook: e2e injects a Relay Adapt stand-in here. */
    __contractApiExecutor?: RailgunExecutorHook;
  }
}

export interface FullyPrivateOpts extends RailgunFundingDeps {
  chain: Chain;
  /** Read provider for fee data (ethers Provider satisfies). */
  publicClient: { getFeeData(): Promise<{ maxFeePerGas: bigint | null; maxPriorityFeePerGas: bigint | null }> };
  batch: { proxyAddress: Address; calls: ContractCall[] };
  /** ERC-20 the broadcaster fee is paid in (the chain's wrapped base token). */
  feeTokenAddress: Address;
  onStage?: (stage: string, phase: string) => void;
}

/**
 * Executes the fully-private deployment batch: estimate with the broadcaster's
 * fee terms, select a broadcaster, prove, and submit via Waku — nothing the
 * user controls appears on-chain. The e2e hook plays Relay Adapt.
 */
export async function executeFullyPrivateBatch(opts: FullyPrivateOpts): Promise<`0x${string}`[]> {
  const stage = opts.onStage ?? ((): void => undefined);
  if (typeof window !== "undefined" && window.__contractApiExecutor) {
    return window.__contractApiExecutor(opts.batch.calls);
  }
  const { bootstrapRailgunSession, calculateBroadcasterFee } = await import("./railgun-session");
  const { selectBroadcaster, createWakuBroadcasterClient } = await import("@mythdao/contract-api/railgun");

  stage("session", "prepared");
  const session = await bootstrapRailgunSession({ ...opts });

  // The broadcaster's fee terms drive the fee calculation, so select first.
  stage("broadcaster", "prepared");
  const { broadcaster, feePerUnitGas } = await selectBroadcaster(
    opts.chain.id,
    opts.feeTokenAddress,
    (s) => stage("broadcaster", s),
  );

  // Estimate the batch with the broadcaster's fee terms so the SDK resolves
  // the fee iteratively; the final fee amount is fixed before proving.
  stage("estimate", "prepared");
  const gasEstimate = await session.sdk.estimateCrossContractCalls({
    unshieldAmounts: [],
    shieldRecipients: [],
    calls: opts.batch.calls,
    sendWithPublicWallet: false,
    feeTokenDetails: { tokenAddress: opts.feeTokenAddress, feePerUnitGas },
  });
  const fees = await opts.publicClient.getFeeData();
  const feeAmount = await calculateBroadcasterFee({
    feeTokenAddress: opts.feeTokenAddress,
    feePerUnitGas,
    gasEstimate,
    publicClient: {
      getFeeData: async () => ({ ...fees, gasPrice: null }),
      waitForTransaction: async () => null,
      getBalance: async () => 0n,
    },
  });
  const selection = {
    client: createWakuBroadcasterClient({
      chainId: opts.chain.id,
      broadcaster,
      overallBatchMinGasPrice: fees.maxFeePerGas ?? 0n,
    }),
    fee: {
      tokenAddress: opts.feeTokenAddress,
      amount: feeAmount,
      recipientAddress: broadcaster.railgunAddress,
    },
    feeTokenDetails: { tokenAddress: opts.feeTokenAddress, feePerUnitGas },
  };

  stage("execute", "prepared");
  const context = session.contextWith(selection);
  const txHashes: `0x${string}`[] = [];
  const iterator = context.execute(opts.batch.calls, {
    onProgress: (p) => stage("proving", `${Math.round(p * 100)}%`),
  });
  let step = await iterator.next();
  while (!step.done) {
    const event = step.value;
    if (event.phase === "failed") throw event.error;
    if (event.phase === "submitted") txHashes.push(event.txHash);
    stage("execute", event.phase);
    step = await iterator.next();
  }
  return step.value.txHashes.length > 0 ? step.value.txHashes : txHashes;
}
