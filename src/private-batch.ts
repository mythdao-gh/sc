import { AbiCoder, concat, getBytes, getCreateAddress, Interface, keccak256, ParamType, Wallet } from "ethers";
import type { Address, Hex, ReadProvider } from "@mythdao/contract-api";

const coder = AbiCoder.defaultAbiCoder();
const encodeAbiParameters = (types: readonly { type: string }[] | string[], values: unknown[]): Hex =>
  coder.encode(types.map((t) => (typeof t === "string" ? t : ParamType.from(t))), values) as Hex;
const encodeFunctionData = (opts: { abi: unknown; functionName: string; args?: unknown[] }): Hex => {
  const iface = new Interface(opts.abi as never);
  const frags = iface.fragments.filter(
    (f): f is import("ethers").FunctionFragment => f.type === "function" && (f as import("ethers").FunctionFragment).name === opts.functionName,
  );
  const frag = frags.length === 1 ? frags[0] : frags.find((f) => f.inputs.length === (opts.args ?? []).length);
  if (!frag) throw new Error(`no overload of ${opts.functionName} takes ${(opts.args ?? []).length} args`);
  return iface.encodeFunctionData(frag, opts.args ?? []) as Hex;
};

import type { ContractCall } from "@mythdao/contract-api";
import {
  AUTHORITY_SALT,
  CREATEX_ADDRESS,
  predictCreateXAddress,
  proxySaltFor,
} from "./deploy.ts";
import { TOKEN_CREATION_BYTECODE } from "./generated/token-bytecode.ts";
import {
  MODULAR_CORE_CREATION_BYTECODE,
  OWNED_AUTHORITY_CREATION_BYTECODE,
  PRIMED_FORWARDER_CREATION_BYTECODE,
} from "./generated/modular-bytecode.ts";
import { createXAbi, primedForwarderAbi } from "./abi.ts";

export interface PrivateBatchOpts {
  name: string;
  symbol: string;
  salt: string;
  owner: Address;
  weth: Address;
  topology: "legacy" | "modular";
  /** The one-time deployer keypair (D) — signs the prime authorization. */
  deployerKey: Hex;
  publicClient: ReadProvider & { getCode(address: string): Promise<string> };
}

export interface PrivateDeployBatch {
  /** Precomputed user-facing address (identical on every chain). */
  proxyAddress: Address;
  /** The implementation the proxy CREATEs at priming (CREATE(proxy, 1)). */
  implAddress: Address;
  /** The batch executed through Relay Adapt: [deployCreate2?, prime(sig)]. */
  calls: ContractCall[];
}

/**
 * Builds the fully-private deployment batch (plan, Phase F): a CREATE2 proxy
 * deploy plus the signature-gated prime, both safe to execute from RAILGUN's
 * Relay Adapt (nothing in the batch authenticates msg.sender). The deployer
 * key D never funds or submits a transaction.
 */
export async function buildPrivateDeployBatch(opts: PrivateBatchOpts): Promise<PrivateDeployBatch> {
  const deployerAccount = new Wallet(opts.deployerKey);
  const proxyInit: Hex = concat([
    PRIMED_FORWARDER_CREATION_BYTECODE,
    encodeAbiParameters([{ type: "address" }], [deployerAccount.address]),
  ]) as Hex;
  const saltType = opts.topology === "modular" ? "modular-core" : "token";
  const proxySalt = proxySaltFor({ salt: opts.salt, name: opts.name, symbol: opts.symbol }, saltType);
  const proxyAddress = predictCreateXAddress(proxyInit, proxySalt);
  const implAddress = getCreateAddress({ from: proxyAddress, nonce: 1n }) as Address;

  const creationCode =
    opts.topology === "modular" ? MODULAR_CORE_CREATION_BYTECODE : TOKEN_CREATION_BYTECODE;
  const config: Hex =
    opts.topology === "modular"
      ? encodeAbiParameters(
          [
            { type: "address" },
            { type: "bytes" },
            { type: "address" },
            { type: "string" },
            { type: "string" },
            { type: "address" },
          ],
          [
            predictCreateXAddress(OWNED_AUTHORITY_CREATION_BYTECODE, AUTHORITY_SALT),
            encodeAbiParameters([{ type: "address" }], [opts.owner]),
            opts.owner,
            opts.name,
            opts.symbol,
            opts.weth,
          ],
        )
      : encodeAbiParameters(
          [{ type: "address" }, { type: "string" }, { type: "string" }, { type: "address" }],
          [opts.owner, opts.name, opts.symbol, opts.weth],
        );

  // EIP-191 over the (proxy, code, config) tuple — mirrors PrimedForwarder's
  // signature-gated prime verification.
  const payloadHash = keccak256(
    encodeAbiParameters(
      [{ type: "address" }, { type: "bytes32" }, { type: "bytes32" }],
      [proxyAddress, keccak256(creationCode), keccak256(config)],
    ),
  );
  const signature = (await deployerAccount.signMessage(getBytes(payloadHash))) as Hex;

  const calls: ContractCall[] = [];
  // The authority module is shared and constructorless; deploy it if missing.
  if (opts.topology === "modular") {
    const authority = predictCreateXAddress(OWNED_AUTHORITY_CREATION_BYTECODE, AUTHORITY_SALT);
    const authorityCode = await opts.publicClient.getCode(authority);
    if (!authorityCode || authorityCode === "0x") {
      calls.push({
        to: CREATEX_ADDRESS,
        data: encodeFunctionData({
          abi: createXAbi,
          functionName: "deployCreate2",
          args: [AUTHORITY_SALT, OWNED_AUTHORITY_CREATION_BYTECODE],
        }),
        tokens: { spends: [], receives: [] },
      });
    }
  }
  // Idempotent: skip the proxy deploy when it already exists on this chain.
  const existing = await opts.publicClient.getCode(proxyAddress);
  if (!existing || existing === "0x") {
    calls.push({
      to: CREATEX_ADDRESS,
      data: encodeFunctionData({
        abi: createXAbi,
        functionName: "deployCreate2",
        args: [proxySalt, proxyInit],
      }),
      tokens: { spends: [], receives: [] },
    });
  }
  calls.push({
    to: proxyAddress,
    data: encodeFunctionData({
      abi: primedForwarderAbi,
      functionName: "prime",
      args: [creationCode, config, signature],
    }),
    tokens: { spends: [], receives: [] },
  });

  return { proxyAddress, implAddress, calls };
}
