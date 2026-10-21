import {
  keccak256,
  type Address,
  type Chain,
  type PublicClient,
  type WalletClient,
} from "viem";
import { NETWORK_CONFIG } from "@railgun-community/shared-models";
import {
  createRailgunContext,
  createRailgunSdk,
  networkNameForChain,
  unshieldFeeBpsForChain,
  type FundingSource,
} from "@gkgo/contract-api/railgun";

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

export interface RailgunBootstrapOpts {
  chain: Chain;
  /** The dashboard's configured RPC URL for the chain (loadProvider needs a URL). */
  rpcUrl: string;
  publicClient: PublicClient;
  /** The connected wallet: signs the derivation messages and self-submits. */
  walletClient: WalletClient;
  account: Address;
  onStatus?: (message: string) => void;
}

/**
 * Lazily bootstraps a real RAILGUN session in the browser — engine start
 * (IndexedDB via level-js, proving artifacts cached in localforage),
 * signature-derived wallet, provider load, QuickSync balance refresh — and
 * returns a FundingSource for private deployments.
 *
 * Submission is self-signed by the connected wallet for now: the funding
 * unshield is publicly linked to it. Broadcaster submission (full anonymity)
 * is the tracked follow-up; the quote notes surface the caveat.
 */
export async function bootstrapRailgunFunding(opts: RailgunBootstrapOpts): Promise<FundingSource> {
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
      async (path) => (await localforage.getItem(`rg-artifact:${path}`)) as string | null,
      async (_dir, path, item) => {
        await localforage.setItem(`rg-artifact:${path}`, item);
      },
      async (path) => (await localforage.getItem(`rg-artifact:${path}`)) !== null,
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

  return createRailgunContext({
    chainId: opts.chain.id,
    railgunAddress: info.railgunAddress,
    sdk,
    publicClient: opts.publicClient,
    unshieldFeeBps: unshieldFeeBpsForChain(opts.chain.id),
    // Self-signed until broadcaster selection is wired: the submitting wallet
    // is visible on-chain (quote notes surface the caveat).
    selfSubmit: (tx) =>
      opts.walletClient.sendTransaction({
        account: opts.account,
        chain: opts.chain,
        to: tx.to,
        data: tx.data,
        value: tx.value,
      }),
  });
}
