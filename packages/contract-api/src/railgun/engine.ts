import type { Address, Hex, PublicClient } from "viem";
import {
  NETWORK_CONFIG,
  TXIDVersion,
  calculateGasPrice,
  type RailgunERC20AmountRecipient,
  type TransactionGasDetails,
} from "@railgun-community/shared-models";
import {
  gasEstimateForUnprovenCrossContractCalls,
  generateCrossContractCallsProof,
  populateProvedCrossContractCalls,
} from "@railgun-community/wallet";
import { networkNameForChain } from "./networks.js";
import type {
  PopulatedRailgunTransaction,
  RailgunExecutionInput,
  RailgunSdk,
} from "./types.js";

/**
 * Binds the real @railgun-community/wallet SDK behind the RailgunSdk
 * interface. Requires a running engine (started by the consumer via
 * startRailgunEngine) with the wallet's merkletrees synced.
 */
export interface RailgunSdkDeps {
  chainId: number;
  railgunWalletId: string;
  encryptionKey: string;
  publicClient: PublicClient;
}

async function gasDetailsFor(
  publicClient: PublicClient,
  gasEstimate: bigint,
): Promise<TransactionGasDetails> {
  const fees = await publicClient.estimateFeesPerGas();
  return {
    evmGasType: 2, // EVMGasType.Type2 — EIP-1559 chains only for Phase B
    gasEstimate,
    maxFeePerGas: fees.maxFeePerGas,
    maxPriorityFeePerGas: fees.maxPriorityFeePerGas,
  };
}

export function createRailgunSdk(deps: RailgunSdkDeps): RailgunSdk {
  const networkName = networkNameForChain(deps.chainId);
  if (!networkName) throw new Error(`RAILGUN is not available on chain ${deps.chainId}.`);
  const txidVersion = TXIDVersion.V2_PoseidonMerkle;

  return {
    async estimateCrossContractCalls(input) {
      const originalGasDetails = await gasDetailsFor(deps.publicClient, 0n);
      const { gasEstimate } = await gasEstimateForUnprovenCrossContractCalls(
        txidVersion,
        networkName,
        deps.railgunWalletId,
        deps.encryptionKey,
        input.unshieldAmounts,
        [], // no NFT unshield
        input.shieldRecipients,
        [],
        input.calls.map((c) => ({ to: c.to, data: c.data, value: c.value ?? 0n })),
        originalGasDetails,
        undefined, // feeTokenDetails: broadcaster fee handled via broadcasterFee param
        input.sendWithPublicWallet,
        input.minGasLimit ?? null,
      );
      return gasEstimate;
    },

    async proveCrossContractCalls(input, onProgress) {
      const gasEstimate = await this.estimateCrossContractCalls(input);
      const gasDetails = await gasDetailsFor(deps.publicClient, gasEstimate);
      await generateCrossContractCallsProof(
        txidVersion,
        networkName,
        deps.railgunWalletId,
        deps.encryptionKey,
        input.unshieldAmounts,
        [],
        input.shieldRecipients,
        [],
        input.calls.map((c) => ({ to: c.to, data: c.data, value: c.value ?? 0n })),
        input.broadcasterFee,
        input.sendWithPublicWallet,
        calculateGasPrice(gasDetails),
        input.minGasLimit ?? null,
        onProgress,
      );
    },

    async populateCrossContractCalls(input) {
      const gasEstimate = await this.estimateCrossContractCalls(input);
      const gasDetails = await gasDetailsFor(deps.publicClient, gasEstimate);
      const response = await populateProvedCrossContractCalls(
        txidVersion,
        networkName,
        deps.railgunWalletId,
        input.unshieldAmounts,
        [],
        input.shieldRecipients,
        [],
        input.calls.map((c) => ({ to: c.to, data: c.data, value: c.value ?? 0n })),
        input.broadcasterFee,
        input.sendWithPublicWallet,
        calculateGasPrice(gasDetails),
        gasDetails,
      );
      const tx = response.transaction as { to?: string; data?: string; value?: bigint };
      if (!tx.to || !tx.data) {
        throw new Error("RAILGUN returned an incomplete populated transaction.");
      }
      const populated: PopulatedRailgunTransaction = {
        to: tx.to as Address,
        data: tx.data as Hex,
        value: tx.value,
      };
      return populated;
    },
  };
}

/** The unshield fee for a chain, in basis points (RAILGUN charges 25 = 0.25%). */
export function unshieldFeeBpsForChain(chainId: number): bigint {
  const networkName = networkNameForChain(chainId);
  if (!networkName) throw new Error(`RAILGUN is not available on chain ${chainId}.`);
  // The published Network type omits the fee fields even though the runtime
  // config carries them (checked against @railgun-community/wallet 11.x's
  // load-provider). Probe defensively; the documented default is 25 bps.
  const network = NETWORK_CONFIG[networkName] as { fees?: { unshieldFeeV2?: string } };
  if (!network.fees?.unshieldFeeV2) return 25n;
  return BigInt(network.fees.unshieldFeeV2);
}

/** Re-export for consumers building broadcaster fees. */
export type { RailgunERC20AmountRecipient };
