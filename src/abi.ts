import type { InterfaceAbi } from "ethers";

/**
 * The public ABI for Token.sol and the ERC-20/cross-chain methods it inherits.
 * Keeping this in the frontend makes the UI build independent of Foundry's out/
 * directory (which is intentionally ignored by git).
 */
export const tokenAbi = [
  {
    type: "function",
    name: "name",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "string" }],
  },
  {
    type: "function",
    name: "symbol",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "string" }],
  },
  {
    type: "function",
    name: "decimals",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "uint8" }],
  },
  {
    type: "function",
    name: "totalSupply",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "balanceOf",
    stateMutability: "view",
    inputs: [{ name: "account", type: "address" }],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "allowance",
    stateMutability: "view",
    inputs: [
      { name: "owner", type: "address" },
      { name: "spender", type: "address" },
    ],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "owner",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "address" }],
  },
  {
    type: "function",
    name: "getLink",
    stateMutability: "view",
    inputs: [{ name: "chain", type: "bytes" }],
    outputs: [
      { name: "gateway", type: "address" },
      { name: "counterpart", type: "bytes" },
    ],
  },
  {
    type: "function",
    name: "approve",
    stateMutability: "nonpayable",
    inputs: [
      { name: "spender", type: "address" },
      { name: "value", type: "uint256" },
    ],
    outputs: [{ name: "", type: "bool" }],
  },
  {
    type: "function",
    name: "transfer",
    stateMutability: "nonpayable",
    inputs: [
      { name: "to", type: "address" },
      { name: "value", type: "uint256" },
    ],
    outputs: [{ name: "", type: "bool" }],
  },
  {
    type: "function",
    name: "transferFrom",
    stateMutability: "nonpayable",
    inputs: [
      { name: "from", type: "address" },
      { name: "to", type: "address" },
      { name: "value", type: "uint256" },
    ],
    outputs: [{ name: "", type: "bool" }],
  },
  {
    type: "function",
    name: "crosschainTransfer",
    stateMutability: "nonpayable",
    inputs: [
      { name: "to", type: "bytes" },
      { name: "amount", type: "uint256" },
    ],
    outputs: [{ name: "", type: "bytes32" }],
  },
  {
    type: "function",
    name: "crosschainTransferFrom",
    stateMutability: "nonpayable",
    inputs: [
      { name: "from", type: "address" },
      { name: "to", type: "bytes" },
      { name: "amount", type: "uint256" },
    ],
    outputs: [{ name: "", type: "bytes32" }],
  },
  {
    type: "function",
    name: "addChain",
    stateMutability: "nonpayable",
    inputs: [
      { name: "gateway", type: "address" },
      { name: "chainId", type: "uint256" },
    ],
    outputs: [],
  },
  {
    type: "function",
    name: "addMargin",
    stateMutability: "nonpayable",
    inputs: [
      { name: "token", type: "address" },
      { name: "amount", type: "uint256" },
    ],
    outputs: [],
  },
  {
    type: "function",
    name: "subMargin",
    stateMutability: "nonpayable",
    inputs: [
      { name: "token", type: "address" },
      { name: "amount", type: "uint256" },
    ],
    outputs: [],
  },
  {
    type: "function",
    name: "deposit",
    stateMutability: "nonpayable",
    inputs: [
      { name: "token", type: "address" },
      { name: "amount", type: "uint256" },
      { name: "target", type: "address" },
      { name: "src", type: "address" },
    ],
    outputs: [{ name: "r", type: "uint256" }],
  },
  {
    type: "function",
    name: "widthdraw",
    stateMutability: "nonpayable",
    inputs: [
      { name: "token", type: "address" },
      { name: "amount", type: "uint256" },
      { name: "target", type: "address" },
    ],
    outputs: [{ name: "result", type: "uint256" }],
  },
  {
    type: "function",
    name: "widthdrawApprove",
    stateMutability: "nonpayable",
    inputs: [
      { name: "token", type: "address" },
      { name: "amount", type: "uint256" },
      { name: "target", type: "address" },
    ],
    outputs: [{ name: "result", type: "uint256" }],
  },
  {
    type: "function",
    name: "transferOwnership",
    stateMutability: "nonpayable",
    inputs: [{ name: "newOwner", type: "address" }],
    outputs: [],
  },
  {
    type: "function",
    name: "renounceOwnership",
    stateMutability: "nonpayable",
    inputs: [],
    outputs: [],
  },
  {
    type: "function",
    name: "receiveMessage",
    stateMutability: "payable",
    inputs: [
      { name: "receiveId", type: "bytes32" },
      { name: "sender", type: "bytes" },
      { name: "payload", type: "bytes" },
    ],
    outputs: [{ name: "", type: "bytes4" }],
  },
] as const satisfies InterfaceAbi;

/** Modular core views and authority-gated administration (ModularTokenCore.sol). */
export const modularCoreAbi = [
  {
    type: "function",
    name: "addMargin",
    stateMutability: "nonpayable",
    inputs: [
      { name: "asset", type: "address" },
      { name: "amount", type: "uint256" },
    ],
    outputs: [],
  },
  {
    type: "function",
    name: "authority",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "address" }],
  },
  {
    type: "function",
    name: "moduleSetFinalized",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "bool" }],
  },
  {
    type: "function",
    name: "managedAssets",
    stateMutability: "view",
    inputs: [{ name: "asset", type: "address" }],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "positionModule",
    stateMutability: "view",
    inputs: [{ name: "asset", type: "address" }],
    outputs: [{ name: "", type: "address" }],
  },
  {
    type: "function",
    name: "positionModuleCount",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "moduleCapabilities",
    stateMutability: "view",
    inputs: [{ name: "module", type: "address" }],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "withdraw",
    stateMutability: "nonpayable",
    inputs: [
      { name: "asset", type: "address" },
      { name: "amount", type: "uint256" },
      { name: "target", type: "address" },
    ],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "withdrawApprove",
    stateMutability: "nonpayable",
    inputs: [
      { name: "asset", type: "address" },
      { name: "amount", type: "uint256" },
      { name: "target", type: "address" },
    ],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "setAuthority",
    stateMutability: "nonpayable",
    inputs: [
      { name: "next", type: "address" },
      { name: "data", type: "bytes" },
    ],
    outputs: [],
  },
  {
    type: "function",
    name: "finalizeModuleSet",
    stateMutability: "nonpayable",
    inputs: [],
    outputs: [],
  },
  {
    type: "event",
    name: "ModuleRegistered",
    inputs: [
      { name: "module", type: "address", indexed: true },
      { name: "capabilities", type: "uint256", indexed: false },
    ],
  },
] as const satisfies InterfaceAbi;

/** The multi-tenant ERC-7786 bridge module entrypoints (ERC7786BridgeModule.sol).
 *  Every call names the tenant core explicitly; the bridge is shared infrastructure. */
export const bridgeModuleAbi = [
  {
    type: "function",
    name: "crosschainTransfer",
    stateMutability: "nonpayable",
    inputs: [
      { name: "core", type: "address" },
      { name: "to", type: "bytes" },
      { name: "amount", type: "uint256" },
    ],
    outputs: [{ name: "", type: "bytes32" }],
  },
  {
    type: "function",
    name: "crosschainTransferFrom",
    stateMutability: "nonpayable",
    inputs: [
      { name: "core", type: "address" },
      { name: "from", type: "address" },
      { name: "to", type: "bytes" },
      { name: "amount", type: "uint256" },
    ],
    outputs: [{ name: "", type: "bytes32" }],
  },
  {
    type: "function",
    name: "addChain",
    stateMutability: "nonpayable",
    inputs: [
      { name: "gateway", type: "address" },
      { name: "chainId", type: "uint256" },
    ],
    outputs: [],
  },
  {
    type: "function",
    name: "getLink",
    stateMutability: "view",
    inputs: [{ name: "chain", type: "bytes" }],
    outputs: [
      { name: "gateway", type: "address" },
      { name: "counterpart", type: "bytes" },
    ],
  },
  {
    type: "function",
    name: "receiveMessage",
    stateMutability: "payable",
    inputs: [
      { name: "receiveId", type: "bytes32" },
      { name: "sender", type: "bytes" },
      { name: "payload", type: "bytes" },
    ],
    outputs: [{ name: "", type: "bytes4" }],
  },
] as const satisfies InterfaceAbi;

/** Authority adapters: OwnedAuthority exposes owner(); NullAuthority exposes isNullAuthority. */
export const authorityAbi = [
  {
    type: "function",
    name: "feeRecipient",
    stateMutability: "view",
    inputs: [{ name: "core", type: "address" }],
    outputs: [{ name: "", type: "address" }],
  },

  {
    type: "function",
    name: "isNullAuthority",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "bool" }],
  },
  {
    type: "function",
    name: "isAuthorized",
    stateMutability: "view",
    inputs: [
      { name: "core", type: "address" },
      { name: "caller", type: "address" },
      { name: "selector", type: "bytes4" },
      { name: "data", type: "bytes" },
    ],
    outputs: [{ name: "", type: "bool" }],
  },
  {
    type: "function",
    name: "ownerOf",
    stateMutability: "view",
    inputs: [{ name: "core", type: "address" }],
    outputs: [{ name: "", type: "address" }],
  },
] as const satisfies InterfaceAbi;

/** The CreateX entrypoint used by script/Deploy.s.sol for deterministic deployments. */
export const createXAbi = [
  {
    type: "function",
    name: "deployCreate2",
    stateMutability: "payable",
    inputs: [
      { name: "salt", type: "bytes32" },
      { name: "initCode", type: "bytes" },
    ],
    outputs: [{ name: "newContract", type: "address" }],
  },
  {
    type: "function",
    name: "deployCreate3",
    stateMutability: "payable",
    inputs: [
      { name: "salt", type: "bytes32" },
      { name: "initCode", type: "bytes" },
    ],
    outputs: [{ name: "newContract", type: "address" }],
  },
] as const satisfies InterfaceAbi;

/** The primed forwarder's own surface (its fallback forwards everything else). */
export const primedForwarderAbi = [
  {
    type: "function",
    name: "prime",
    stateMutability: "nonpayable",
    inputs: [
      { name: "creationCode", type: "bytes" },
      { name: "config", type: "bytes" },
    ],
    outputs: [{ name: "impl", type: "address" }],
  },
  {
    type: "function",
    name: "prime",
    stateMutability: "nonpayable",
    inputs: [
      { name: "creationCode", type: "bytes" },
      { name: "config", type: "bytes" },
      { name: "signature", type: "bytes" },
    ],
    outputs: [{ name: "impl", type: "address" }],
  },
  {
    type: "function",
    name: "primed",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "bool" }],
  },
  {
    type: "function",
    name: "implementation",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "address" }],
  },
] as const satisfies InterfaceAbi;

/** The subset of OpenZeppelin's AxelarGatewayAdapter the UI reads to prepare gas payments. */
export const axelarAdapterAbi = [
  {
    type: "function",
    name: "getAxelarChain",
    stateMutability: "view",
    inputs: [{ name: "input", type: "bytes" }],
    outputs: [{ name: "output", type: "string" }],
  },
  {
    type: "function",
    name: "getRemoteGateway",
    stateMutability: "view",
    inputs: [{ name: "chain", type: "bytes" }],
    outputs: [{ name: "", type: "bytes" }],
  },
] as const satisfies InterfaceAbi;

/** AxelarGasService — prepays destination-chain execution for a callContract message. */
export const axelarGasServiceAbi = [
  {
    type: "function",
    name: "payNativeGasForContractCall",
    stateMutability: "payable",
    inputs: [
      { name: "sender", type: "address" },
      { name: "destinationChain", type: "string" },
      { name: "destinationContractAddress", type: "string" },
      { name: "payload", type: "bytes" },
      { name: "refundAddress", type: "address" },
    ],
    outputs: [],
  },
] as const satisfies InterfaceAbi;
