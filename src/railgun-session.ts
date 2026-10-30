import {
  keccak256,
  type Address,
  type Chain,
  type Hex,
  type PublicClient,
  type WalletClient,
} from "viem";
import { NETWORK_CONFIG } from "@railgun-community/shared-models";
import {
  createRailgunContext,
  createRailgunSdk,
  networkNameForChain,
  unshieldFeeBpsForChain,
  type BroadcasterSelection,
  type FundingSource,
} from "@gkgo/contract-api/railgun";

export interface RailgunSession {
  sdk: ReturnType<typeof createRailgunSdk>;
  railgunAddress: string;
  chainId: number;
  publicClient: PublicClient;
  unshieldFeeBps: bigint;
  selfSubmit: (tx: { to: Address; data: Hex; value?: bigint }) => Promise<Hex>;
  /** Build the execution context, optionally with a broadcaster selection. */
  contextWith: (broadcaster?: BroadcasterSelection) => ReturnType<typeof createRailgunContext>;
}

/**
 * Fixed derivation message: one wallet signature deterministically derives both
 * the RAILGUN encryption key and the wallet mnemonic (the Railway-style
 * signature-derived wallet). It authorizes nothing and costs no gas.
 */
const RAILGUN_DERIVATION_MESSAGE =
  "Sign this message to derive your RAILGUN credentials for the token dashboard.\n\n" +
  "This is not a transaction and costs no gas.";

/** The engine is a page-lifetime singleton. */
let engineStarted = false;

/**
 * The broadcaster fee for a transaction: the broadcaster's per-gas token rate
 * times the estimated gas, via the wallet SDK's fee calculator.
 */
export async function calculateBroadcasterFee(opts: {
  feeTokenAddress: Address;
  feePerUnitGas: bigint;
  gasEstimate: bigint;
  publicClient: PublicClient;
}): Promise<bigint> {
  const { calculateBroadcasterFeeERC20Amount } = await import("@railgun-community/wallet");
  const fees = await opts.publicClient.estimateFeesPerGas();
  const fee = calculateBroadcasterFeeERC20Amount(
    { tokenAddress: opts.feeTokenAddress, feePerUnitGas: opts.feePerUnitGas },
    {
      evmGasType: 2, // EVMGasType.Type2 — EIP-1559 chains
      gasEstimate: opts.gasEstimate,
      maxFeePerGas: fees.maxFeePerGas,
      maxPriorityFeePerGas: fees.maxPriorityFeePerGas,
    },
  );
  return fee.amount;
}

export interface RailgunBootstrapOpts {
  chain: Chain;
  /** The dashboard's configured RPC URL for the chain (loadProvider needs a URL). */
  rpcUrl: string;
  publicClient: PublicClient;
  /** The connected wallet: signs the derivation messages and self-submits. */
  walletClient: WalletClient;
  account: Address;
  /** ERC-20 the broadcaster fee is paid in; enables anonymous broadcaster funding. */
  feeTokenAddress?: Address;
  onStatus?: (message: string) => void;
}

/**
 * Lazily bootstraps a real RAILGUN session in the browser — engine start
 * (IndexedDB via level-js, proving artifacts cached in localforage),
 * signature-derived wallet, provider load, QuickSync balance refresh — and
 * returns a FundingSource for private deployments.
 *
 * Submission is self-signed by the connected wallet unless a broadcaster is
 * selected for the context at execute time (full anonymity via Waku).
 */
export async function bootstrapRailgunSession(opts: RailgunBootstrapOpts): Promise<RailgunSession> {
  return bootstrapRailgunFundingInner(opts);
}

/**
 * Funding-source view of the session (private-deploy pipeline, Phase C).
 *
 * With a fee token configured, funding selects a Broadcaster and the unshield
 * is submitted over Waku — the connected wallet never signs, so the
 * wallet→ephemeral-deployer link disappears from the chain. Without one (or
 * when no broadcaster is available for the fee token), it falls back to a
 * self-signed submission and the submitter is visible on-chain.
 */
export async function bootstrapRailgunFunding(opts: RailgunBootstrapOpts): Promise<FundingSource> {
  const session = await bootstrapRailgunFundingInner(opts);
  if (!opts.feeTokenAddress) {
    return session.contextWith();
  }
  const status = opts.onStatus ?? ((): void => undefined);
  const { selectBroadcasterForContext } = await import("@gkgo/contract-api/railgun");
  try {
    // The unshield's own gas estimate drives the broadcaster fee; the SDK
    // prices the fee from these terms when proving the funding transaction.
    // A shape-only estimate: the unshield's gas is roughly constant for a given
    // amount; the SDK prices the broadcaster fee from the selected broadcaster's
    // feePerUnitGas when it populates the funding transaction.
    const gasEstimate = await session.sdk.estimateNativeUnshield({
      to: opts.account ?? "0x0000000000000000000000000000000000000000",
      amount: 0n,
      sendWithPublicWallet: false,
    });
    const feeAmount = await calculateBroadcasterFee({
      feeTokenAddress: opts.feeTokenAddress,
      feePerUnitGas: 1n,
      gasEstimate,
      publicClient: opts.publicClient,
    });
    const selection = await selectBroadcasterForContext({
      chainId: opts.chain.id,
      feeTokenAddress: opts.feeTokenAddress,
      feeAmount,
      overallBatchMinGasPrice: (await opts.publicClient.estimateFeesPerGas()).maxFeePerGas ?? 0n,
      onStatus: (s) => status(`broadcaster: ${s}`),
    });
    status("broadcaster selected — funding will be submitted anonymously over Waku");
    return session.contextWith(selection);
  } catch (error) {
    status(
      `broadcaster selection failed (${error instanceof Error ? error.message : String(error)}); ` +
        "falling back to a self-signed funding submission — the submitting wallet will be visible on-chain",
    );
    return session.contextWith();
  }
}

async function bootstrapRailgunFundingInner(opts: RailgunBootstrapOpts): Promise<RailgunSession> {
  const networkName = networkNameForChain(opts.chain.id);
  if (!networkName) throw new Error(`RAILGUN is not available on chain ${opts.chain.id}.`);
  const status = opts.onStatus ?? ((): void => undefined);

  // Heavy, Node-oriented modules load lazily and only when privacy mode runs.
  const wallet = await import("@railgun-community/wallet");
  const { Mnemonic } = await import("@railgun-community/engine");
  const { default: Level } = await import("level-js");
  const { default: localforage } = await import("localforage");

  if (!engineStarted) {
    status("Starting the RAILGUN engine (first run downloads proving artifacts)…");
    const artifactStore = new wallet.ArtifactStore(
      async (path: string) => (await localforage.getItem(`rg-artifact:${path}`)) as string | null,
      async (_dir: string, path: string, item: string | Uint8Array) => {
        await localforage.setItem(`rg-artifact:${path}`, item);
      },
      async (path: string) => (await localforage.getItem(`rg-artifact:${path}`)) !== null,
    );
    await wallet.startRailgunEngine(
      "gkgo-token-dashboard",
      // SAFETY: level-js@6 implements the AbstractLevelDOWN interface the
      // engine expects; it ships no TypeScript types, so the ambient
      // declaration in src/types/level-js.d.ts is the untyped boundary.
      new Level("railgun-dashboard") as never,
      false,
      artifactStore,
      false, // useNativeArtifacts: false → wasm artifacts via the store (browser)
      false, // do not skip merkletree scans
    );
    engineStarted = true;
  }

  status("Deriving RAILGUN credentials (one signature)…");
  const signature = await opts.walletClient.signMessage({
    account: opts.account,
    message: RAILGUN_DERIVATION_MESSAGE,
  });
  const encryptionKey = keccak256(signature);
  const mnemonic = Mnemonic.fromEntropy(encryptionKey);

  const info = await wallet.createRailgunWallet(encryptionKey, mnemonic, undefined);

  status("Connecting the RAILGUN provider…");
  await wallet.loadProvider(
    { chainId: opts.chain.id, providers: [{ provider: opts.rpcUrl, priority: 1, weight: 1 }] },
    networkName,
  );

  const shieldPrivateKey = keccak256(
    await opts.walletClient.signMessage({
      account: opts.account,
      message: wallet.getShieldPrivateKeySignatureMessage(),
    }),
  );

  status("Syncing shielded balances (QuickSync)…");
  await wallet.refreshBalances(NETWORK_CONFIG[networkName].chain, [info.id]);

  const sdk = createRailgunSdk({
    chainId: opts.chain.id,
    railgunWalletId: info.id,
    encryptionKey,
    publicClient: opts.publicClient,
    publicWalletAddress: opts.account,
    shieldPrivateKey,
    railgunAddress: info.railgunAddress,
  });

  const selfSubmit = (tx: { to: Address; data: Hex; value?: bigint }): Promise<Hex> =>
    opts.walletClient.sendTransaction({
      account: opts.account,
      chain: opts.chain,
      to: tx.to,
      data: tx.data,
      value: tx.value,
    });

  return {
    sdk,
    railgunAddress: info.railgunAddress,
    chainId: opts.chain.id,
    publicClient: opts.publicClient,
    unshieldFeeBps: unshieldFeeBpsForChain(opts.chain.id),
    selfSubmit,
    contextWith: (broadcaster?: BroadcasterSelection) =>
      createRailgunContext({
        chainId: opts.chain.id,
        railgunAddress: info.railgunAddress,
        sdk,
        publicClient: opts.publicClient,
        unshieldFeeBps: unshieldFeeBpsForChain(opts.chain.id),
        broadcaster,
        // Self-signed fallback: the submitting wallet is visible on-chain
        // (the quote notes surface the caveat).
        selfSubmit,
      }),
  };
}
