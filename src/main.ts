import {
  concat,
  createPublicClient,
  createWalletClient,
  custom,
  encodeAbiParameters,
  encodeFunctionData,
  formatUnits,
  getAddress,
  http,
  isAddress,
  parseEther,
  parseUnits,
  zeroAddress,
  type Address,
  type EIP1193Provider,
  type Hash,
  type Hex,
  type PublicClient,
  type WalletClient,
} from "viem";
import {
  primedForwarderAbi,
  authorityAbi,
  axelarAdapterAbi,
  axelarGasServiceAbi,
  bridgeModuleAbi,
  createXAbi,
  modularCoreAbi,
  tokenAbi,
} from "./abi";
import { createDirectContext } from "@gkgo/contract-api";
import { generatePrivateKey } from "viem/accounts";
import {
  createEphemeralWallet,
  deployPrivately,
  executeFullyPrivateBatch,
  isPrivacySupported,
  resolveRailgunFunding,
} from "./privacy";
import { buildPrivateDeployBatch } from "./private-batch";
import { formatEvmV1 } from "./interop";
import {
  AUTHORITY_SALT,
  buildInitCode,
  CREATEX_ADDRESS,
  DEFAULT_TOKEN_NAME,
  DEFAULT_TOKEN_SALT,
  DEFAULT_TOKEN_SYMBOL,
  deploymentConfigFromSearch,
  predictCreateXAddress,
  proxySaltFor,
  saltFromText,
  wethForChain,
} from "./deploy";
import {
  buildCreateSafeCalldata,
  buildSafeSetupInitializer,
  classifyOwnerAddress,
  predictSafeAddress,
  safeAddressesForChain,
  safeOverridesFromSearch,
  type SafeDeploymentAddresses,
} from "./safe-owner";
import {
  TOKEN_COMPILER_VERSION,
  TOKEN_CONTRACT_IDENTIFIER,
  TOKEN_CREATION_BYTECODE,
} from "./generated/token-bytecode";
import {
  MODULAR_CORE_CREATION_BYTECODE,
  OWNED_AUTHORITY_CREATION_BYTECODE,
  PRIMED_FORWARDER_CREATION_BYTECODE,
} from "./generated/modular-bytecode";
import {
  CONTRACT_ADDRESS,
  DEFAULT_CHAIN_ID,
  GAS_SERVICE_ADDRESS,
  RELAY_API_KEY,
  RELAY_API_URL,
  SUPPORTED_CHAINS,
  getRpcUrl,
  getSupportedChain,
  shortenAddress,
} from "./config";
import "./style.css";

declare global {
  interface Window {
    ethereum?: EIP1193Provider;
  }
}

type ReadClient = PublicClient;
type WriteClient = WalletClient;
type NoticeKind = "info" | "success" | "warning" | "error";

type WalletRegistration = {
  id: string;
  provider: EIP1193Provider;
  name: string;
  rdns?: string;
};

type Eip6963ProviderDetail = {
  info?: {
    uuid?: string;
    name?: string;
    rdns?: string;
  };
  provider?: EIP1193Provider;
};

const app = document.querySelector<HTMLDivElement>("#app");
if (!app) throw new Error("The #app element is missing");

const ownerPanel = byId<HTMLDivElement>("owner-panel");
const connectButton = byId<HTMLButtonElement>("connect-button");
const networkPill = byId<HTMLSpanElement>("network-pill");
const walletSelect = byId<HTMLSelectElement>("wallet-select");
const networkSelect = byId<HTMLSelectElement>("network-select");
const contractAddressElement = byId<HTMLElement>("contract-address");
const copyAddressButton = byId<HTMLButtonElement>("copy-address");
const configNotice = byId<HTMLDivElement>("config-notice");
const chainNotice = byId<HTMLDivElement>("chain-notice");
const statusNotice = byId<HTMLDivElement>("status-notice");
const activityList = byId<HTMLOListElement>("activity-list");

let provider: EIP1193Provider | undefined = window.ethereum;
let activeWalletId: string | undefined = provider ? "injected" : undefined;
const walletRegistrations = new Map<string, WalletRegistration>();
let selectedChainId = DEFAULT_CHAIN_ID;
let readClient: ReadClient | undefined;
let walletClient: WriteClient | undefined;
let account: Address | undefined;
let chainId: number | undefined;
let tokenName = "Token";
let tokenSymbol = "TOKEN";
let tokenDecimals = 18;
let contractStateReady = false;
let ownerAddress: Address | undefined;
type Topology = "legacy" | "modular";
let topology: Topology | undefined;
let authorityAddress: Address | undefined;
let authorityOwner: Address | undefined;
let moduleSetFinalized = false;
let bridgeAddress: Address | undefined;
let authorityAuthorized = false;
let authorityIsNull = false;
let ownerPanelIsRendered = false;
let refreshGeneration = 0;
let activeContractAddress: Address | undefined = CONTRACT_ADDRESS;
let createXAvailable: boolean | undefined;
let lastDeployment: DeploymentResult | undefined;
let boundProvider: EIP1193Provider | undefined;
let boundProviderHandlers: {
  accountsChanged: (accounts: Address[]) => void;
  chainChanged: (chainId: string) => void;
  disconnect: () => void;
} | undefined;

function renderWalletOptions(): void {
  walletSelect.replaceChildren();
  const placeholder = document.createElement("option");
  placeholder.value = "";
  placeholder.textContent = walletRegistrations.size > 0 ? "Select wallet" : "No wallet detected";
  placeholder.selected = !activeWalletId;
  walletSelect.append(placeholder);

  for (const wallet of walletRegistrations.values()) {
    const option = document.createElement("option");
    option.value = wallet.id;
    option.textContent = wallet.rdns ? `${wallet.name} · ${wallet.rdns}` : wallet.name;
    option.selected = wallet.id === activeWalletId;
    walletSelect.append(option);
  }
  walletSelect.disabled = walletRegistrations.size === 0;
}

function registerWallet(wallet: WalletRegistration): void {
  const existing = [...walletRegistrations.entries()].find(([, entry]) => entry.provider === wallet.provider);
  if (existing && existing[0] === "injected" && wallet.id !== "injected") {
    walletRegistrations.delete("injected");
    if (activeWalletId === "injected") activeWalletId = wallet.id;
  }
  walletRegistrations.set(wallet.id, wallet);
  if (!provider) {
    provider = wallet.provider;
    activeWalletId = wallet.id;
    wireProviderEvents();
  }
  renderWalletOptions();
}

function handleAnnounceProvider(event: Event): void {
  const detail = (event as CustomEvent<Eip6963ProviderDetail>).detail;
  const id = detail?.info?.uuid?.trim() || detail?.info?.rdns?.trim();
  if (!id || !detail.provider) return;
  registerWallet({
    id,
    provider: detail.provider,
    name: detail.info?.name?.trim() || "Injected wallet",
    rdns: detail.info?.rdns?.trim(),
  });
}

async function selectWallet(walletId: string): Promise<void> {
  const wallet = walletRegistrations.get(walletId);
  if (!wallet || wallet.provider === provider) {
    if (wallet) activeWalletId = wallet.id;
    renderWalletOptions();
    return;
  }

  unwireProviderEvents();
  provider = wallet.provider;
  activeWalletId = wallet.id;
  resetWallet();
  wireProviderEvents();
  renderWalletOptions();
  await syncWallet();
}

function createReadClient(targetChainId: number, transportProvider?: EIP1193Provider): ReadClient | undefined {
  const chain = getSupportedChain(targetChainId);
  if (!chain) return undefined;
  if (transportProvider) return createPublicClient({ chain, transport: custom(transportProvider) });
  const rpcUrl = getRpcUrl(targetChainId);
  return rpcUrl ? createPublicClient({ chain, transport: http(rpcUrl) }) : undefined;
}

function createWalletClientForChain(targetChainId: number, transportProvider: EIP1193Provider): WriteClient | undefined {
  const chain = getSupportedChain(targetChainId);
  return chain ? createWalletClient({ chain, transport: custom(transportProvider) }) : undefined;
}

function byId<T extends HTMLElement>(id: string): T {
  const element = document.getElementById(id);
  if (!element) throw new Error(`Missing #${id}`);
  return element as T;
}

function formById(id: string): HTMLFormElement {
  return byId<HTMLFormElement>(id);
}

const SESSION_DEPLOYMENT_PREFIX = "modular-token.session-deployment.";

function sessionDeploymentKey(targetChainId: number): string {
  return `${SESSION_DEPLOYMENT_PREFIX}${targetChainId}`;
}

function restoreSessionDeployment(targetChainId: number): void {
  activeContractAddress = CONTRACT_ADDRESS;
  try {
    const stored = sessionStorage.getItem(sessionDeploymentKey(targetChainId));
    if (stored && isAddress(stored)) activeContractAddress = getAddress(stored);
  } catch {
    // Storage can be unavailable in privacy-restricted contexts; use the build-time address.
  }
  renderContractAddress();
}

function setActiveContract(address: Address): void {
  activeContractAddress = address;
  if (chainId !== undefined) {
    try {
      sessionStorage.setItem(sessionDeploymentKey(chainId), address);
    } catch {
      // A session-only override is still useful when storage is unavailable.
    }
  }
  renderContractAddress();
}

function renderContractAddress(): void {
  contractAddressElement.textContent = activeContractAddress ?? "Not configured";
  contractAddressElement.title = activeContractAddress ?? "";
  const configured = CONTRACT_ADDRESS && activeContractAddress && sameAddress(CONTRACT_ADDRESS, activeContractAddress);
  const chipLabel = contractAddressElement.closest(".contract-chip")?.querySelector<HTMLElement>(".chip-label");
  if (chipLabel) chipLabel.textContent = configured ? "Deterministic contract" : "Session deployment";
}

function requireContractAddress(): Address {
  if (!activeContractAddress) throw new Error("Deploy a token or configure VITE_TOKEN_ADDRESS and rebuild the UI first.");
  return activeContractAddress;
}

function setText(id: string, value: string): void {
  byId<HTMLElement>(id).textContent = value;
}

function getText(id: string): string {
  return byId<HTMLElement>(id).textContent ?? "";
}

/** Reads a textarea form control (getInput only handles single-line inputs). */
function getTextarea(form: HTMLFormElement, name: string): string {
  const field = form.elements.namedItem(name);
  if (field instanceof HTMLTextAreaElement && field.value.trim()) return field.value.trim();
  throw new Error(`Enter a value for ${name}.`);
}

function setTitle(id: string, value: string): void {
  byId<HTMLElement>(id).title = value;
}

function setNotice(element: HTMLElement, message: string | undefined, kind: NoticeKind = "info"): void {
  element.textContent = message ?? "";
  element.className = `notice${message ? ` notice-${kind}` : " hidden"}`;
}

function setStatus(message: string, kind: NoticeKind = "info"): void {
  setNotice(statusNotice, message, kind);
}

function addActivity(message: string, kind: NoticeKind = "info"): void {
  const empty = activityList.querySelector(".empty-activity");
  empty?.remove();
  const item = document.createElement("li");
  item.className = `activity-item activity-${kind}`;
  const time = document.createElement("time");
  time.dateTime = new Date().toISOString();
  time.textContent = new Date().toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  const text = document.createElement("span");
  text.textContent = message;
  item.append(time, text);
  activityList.prepend(item);
  while (activityList.children.length > 8) activityList.lastElementChild?.remove();
}

function getInput(form: HTMLFormElement, name: string): string {
  const field = form.elements.namedItem(name);
  if (!(field instanceof HTMLInputElement) || !field.value.trim()) {
    throw new Error(`Enter a value for ${name}.`);
  }
  return field.value.trim();
}

function parseAddress(value: string, label: string): Address {
  if (!isAddress(value)) throw new Error(`${label} must be a valid address.`);
  return getAddress(value);
}

function parseChainId(value: string): number {
  if (!/^\d+$/.test(value)) throw new Error("Destination chain must be a positive chain id.");
  const id = Number(value);
  if (!Number.isSafeInteger(id) || id <= 0) throw new Error("Destination chain must be a positive chain id.");
  if (chainId !== undefined && id === chainId) throw new Error("Destination must be a different chain.");
  return id;
}

function getCheckbox(form: HTMLFormElement, name: string): boolean {
  const field = form.elements.namedItem(name);
  return field instanceof HTMLInputElement && field.checked;
}

function getOptionalInput(form: HTMLFormElement, name: string): string {
  const field = form.elements.namedItem(name);
  return field instanceof HTMLInputElement ? field.value.trim() : "";
}

function parseUint(value: string, label: string): bigint {
  if (!/^\d+$/.test(value)) throw new Error(`${label} must be a non-negative integer.`);
  return BigInt(value);
}

function parseTokenAmount(value: string): bigint {
  try {
    return parseUnits(value, tokenDecimals);
  } catch {
    throw new Error(`Amount must be a valid ${tokenDecimals}-decimal token amount.`);
  }
}

function parseBytes(value: string, label: string): Hex {
  if (!/^0x(?:[0-9a-fA-F]{2})*$/.test(value)) {
    throw new Error(`${label} must be an even-length 0x-prefixed hex value.`);
  }
  return value as Hex;
}

function parseBytes32(value: string, label: string): Hex {
  if (!/^0x[0-9a-fA-F]{64}$/.test(value)) {
    throw new Error(`${label} must be exactly 32 bytes.`);
  }
  return value as Hex;
}

function formatTokenAmount(value: bigint): string {
  const formatted = formatUnits(value, tokenDecimals);
  const [whole, fraction] = formatted.split(".");
  const grouped = whole.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  const trimmedFraction = fraction?.replace(/0+$/, "").slice(0, 8);
  return trimmedFraction ? `${grouped}.${trimmedFraction}` : grouped;
}

function sameAddress(left: string | undefined, right: string | undefined): boolean {
  if (!left || !right) return false;
  return left.toLowerCase() === right.toLowerCase();
}

function getErrorMessage(error: unknown): string {
  if (error instanceof Error) {
    const message = error.message.replace(/^Execution reverted with reason:\s*/i, "");
    return message.length > 240 ? `${message.slice(0, 237)}…` : message;
  }
  return "The wallet or contract rejected the request.";
}

function getConfiguredClient(): ReadClient {
  requireContractAddress();
  if (!readClient) throw new Error("Select a supported deployed network before reading the contract.");
  return readClient;
}

function assertWriteReady(): { client: WriteClient; sender: Address } {
  requireContractAddress();
  if (!walletClient || !account) throw new Error("Connect a wallet before sending a transaction.");
  if (!getSupportedChain(chainId)) {
    throw new Error("Switch your wallet to one of the deployed networks before sending transactions.");
  }
  return { client: walletClient, sender: account };
}

type GasPayment = {
  adapter: Address;
  destinationChain: string;
  destinationAdapter: string;
  payload: Hex;
};

/**
 * Rebuilds the exact Axelar callContract parameters the adapter emits for a given
 * cross-chain transfer. Axelar matches gas payments to messages by
 * (sender, destinationChain, destinationContractAddress, payloadHash), so the payload
 * must be byte-identical to the real transfer's payload.
 */
async function buildGasPayment(
  destChainId: number,
  from: Address,
  to: Hex,
  recipient: Address,
  amount: bigint,
): Promise<GasPayment> {
  const client = getConfiguredClient();
  if (!chainId) throw new Error("Wallet chain is unknown.");
  const chainOnly = formatEvmV1(destChainId);

  // The ERC-7786 counterpart is the token for the legacy monolith and the bridge
  // module for the modular core; the adapter is discovered through that counterpart.
  const counterpart = topology === "modular" ? bridgeAddress : requireContractAddress();
  if (!counterpart) throw new Error("No bridge module was discovered for this modular core.");
  const [gateway] = await client.readContract({
    address: counterpart,
    abi: topology === "modular" ? bridgeModuleAbi : tokenAbi,
    functionName: "getLink",
    args: [chainOnly],
  });
  if (!gateway || gateway === zeroAddress) {
    throw new Error(`No cross-chain link to chain ${destChainId} is registered on this token.`);
  }

  let destinationChain: string;
  let destinationAdapter: string;
  try {
    destinationChain = await client.readContract({
      address: gateway,
      abi: axelarAdapterAbi,
      functionName: "getAxelarChain",
      args: [chainOnly],
    });
    const remoteGateway = await client.readContract({
      address: gateway,
      abi: axelarAdapterAbi,
      functionName: "getRemoteGateway",
      args: [chainOnly],
    });
    destinationAdapter = getAddress(`0x${remoteGateway.slice(-40)}`);
  } catch {
    throw new Error("The link gateway for that chain is not the Axelar adapter; gas prepayment is unavailable.");
  }

  // Mirrors BridgeFungible._crosschainTransfer for the legacy monolith, and the
  // multi-tenant bridge's extended payload (core appended) for modular cores.
  const tokenPayload = topology === "modular"
    ? encodeAbiParameters(
        [{ type: "bytes" }, { type: "bytes" }, { type: "uint256" }, { type: "address" }],
        [formatEvmV1(chainId, from), recipient, amount, requireContractAddress()],
      )
    : encodeAbiParameters(
        [{ type: "bytes" }, { type: "bytes" }, { type: "uint256" }],
        [formatEvmV1(chainId, from), recipient, amount],
      );
  // Mirrors AxelarGatewayAdapter.sendMessage: abi.encode(senderIA, recipientIA, tokenPayload)
  const payload = encodeAbiParameters(
    [{ type: "bytes" }, { type: "bytes" }, { type: "bytes" }],
    [formatEvmV1(chainId, counterpart), to, tokenPayload],
  );
  return { adapter: gateway, destinationChain, destinationAdapter, payload };
}

function submitGasPayment(payment: GasPayment, gasEth: string): Promise<Hash> {
  const { client, sender } = assertWriteReady();
  const value = parseEther(gasEth || "0.0005");
  if (value <= 0n) throw new Error("Gas amount must be a positive native-token value.");
  return client.writeContract({
    address: GAS_SERVICE_ADDRESS,
    abi: axelarGasServiceAbi,
    functionName: "payNativeGasForContractCall",
    args: [payment.adapter, payment.destinationChain, payment.destinationAdapter, payment.payload, sender],
    account: sender,
    chain: getSupportedChain(chainId),
    value,
  });
}

async function writeCall(
  address: Address,
  abi: readonly unknown[],
  functionName: string,
  args: readonly unknown[],
): Promise<Hash> {
  const { client, sender } = assertWriteReady();
  // Contract interactions route through the contract-api direct context; the
  // dashboard keeps its own receipt handling, so we stop at `submitted`.
  const chain = getSupportedChain(chainId);
  if (!chain) throw new Error(`Unsupported chain ${chainId}.`);
  const context = createDirectContext({ walletClient: client, account: sender, chain });
  // Cast the whole params object: viem's generic inference can't resolve
  // per-field `never` casts, and the dashboard handles ABIs as opaque blobs.
  const data = encodeFunctionData({ abi, functionName, args } as never);
  for await (const event of context.execute([{ to: address, data }])) {
    if (event.phase === "submitted") return event.txHash;
    if (event.phase === "failed") throw event.error;
  }
  throw new Error("Execution finished without submitting a transaction.");
}

async function writeContract(
  functionName: string,
  args: readonly unknown[],
): Promise<Hash> {
  return writeCall(requireContractAddress(), tokenAbi, functionName, args);
}

async function writeBridge(
  functionName: string,
  args: readonly unknown[],
): Promise<Hash> {
  if (!bridgeAddress) throw new Error("No bridge module was discovered for this modular core.");
  return writeCall(bridgeAddress, bridgeModuleAbi, functionName, args);
}

async function waitForTransaction(hash: Hash, client = readClient): Promise<void> {
  if (!client) return;
  const receipt = await client.waitForTransactionReceipt({ hash });
  if (receipt.status === "reverted") throw new Error("The transaction was reverted.");
}

async function runTransaction(
  form: HTMLFormElement,
  description: string,
  action: () => Promise<Hash>,
): Promise<boolean> {
  const submit = form.querySelector<HTMLButtonElement>("button[type=submit]");
  if (submit) {
    submit.disabled = true;
    submit.dataset.originalText = submit.textContent ?? "Submit";
    submit.textContent = "Waiting for wallet…";
  }
  try {
    const confirmationClient = readClient;
    const hash = await action();
    setStatus(`${description} submitted: ${shortenAddress(hash, 10)}`, "info");
    addActivity(`${description} submitted (${shortenAddress(hash, 10)})`, "info");
    if (submit) submit.textContent = "Waiting for confirmation…";
    await waitForTransaction(hash, confirmationClient);
    setStatus(`${description} confirmed.`, "success");
    addActivity(`${description} confirmed`, "success");
    await refreshContractState();
    return true;
  } catch (error) {
    const message = getErrorMessage(error);
    setStatus(message, "error");
    addActivity(`${description} failed: ${message}`, "error");
    return false;
  } finally {
    if (submit) {
      submit.disabled = false;
      submit.textContent = submit.dataset.originalText ?? "Submit";
      delete submit.dataset.originalText;
    }
    updateFormAvailability();
  }
}

const SOURCIFY_CHAIN_IDS = new Set([1, 10, 42161, 8453]);

type DeploymentResult = { address: Address; hash: Hash; chainId: number; viaCreateX: boolean };

function updateDeployControls(): void {
  const form = formById("deploy-form");
  const button = form.querySelector<HTMLButtonElement>("button[type=submit]");
  const ready = Boolean(
    TOKEN_CREATION_BYTECODE && walletClient && account && getSupportedChain(chainId) && createXAvailable !== undefined,
  );
  if (button) button.disabled = !ready;
  const sameNetwork = lastDeployment?.chainId === chainId;
  byId<HTMLButtonElement>("use-deployment-button").disabled = !sameNetwork;
  byId<HTMLButtonElement>("verify-button").disabled = !sameNetwork || !SOURCIFY_CHAIN_IDS.has(chainId ?? 0);
  updateDeployPreview();
}

function updateDeployPreview(): void {
  const form = formById("deploy-form");
  const output = byId<HTMLOutputElement>("deploy-predicted");
  const ownerValue = getOptionalInput(form, "owner");
  const saltText = getOptionalInput(form, "salt") || DEFAULT_TOKEN_SALT;
  const name = getOptionalInput(form, "name") || DEFAULT_TOKEN_NAME;
  const symbol = getOptionalInput(form, "symbol") || DEFAULT_TOKEN_SYMBOL;
  if (!ownerValue || !isAddress(ownerValue)) {
    output.textContent = "Enter a valid owner to preview the deployment address.";
    return;
  }
  if (createXAvailable === undefined) {
    output.textContent = "Checking whether CreateX is deployed on this network…";
    return;
  }
  if (!createXAvailable) {
    output.textContent = "CreateX not found on this network; direct CREATE will return the address after confirmation.";
    return;
  }
  try {
    const salt = saltFromText(saltText);
    const initCode = buildInitCode(TOKEN_CREATION_BYTECODE, getAddress(ownerValue), name, symbol, wethForChain(chainId ?? 1));
    output.textContent = `Predicted address: ${predictCreateXAddress(initCode, salt)}`;
  } catch (error) {
    output.textContent = getErrorMessage(error);
  }
}

// ── Owner identity & Safe creation (T-1.1) ──────────────────────────────────────────

let ownerClassifyToken = 0;
let currentSafeAddresses: SafeDeploymentAddresses | null = null;

/** Live owner-field classification: EOA / Safe (N-of-M) / other contract / zero. */
async function classifyDeployOwner(): Promise<void> {
  const form = formById("deploy-form");
  const ownerInput = form.elements.namedItem("owner");
  const output = byId<HTMLElement>("deploy-owner-status");
  const token = ++ownerClassifyToken;
  const render = (text: string, tone: "info" | "error" = "info") => {
    if (token !== ownerClassifyToken) return; // superseded by a newer input
    output.textContent = text;
    output.dataset.tone = tone;
  };
  const value = ownerInput instanceof HTMLInputElement ? ownerInput.value.trim() : "";
  if (!value || !isAddress(value)) return render("");
  const client = readClient;
  if (!client) return render("Connect to a network to verify this owner address.");
  try {
    const status = await classifyOwnerAddress(client, getAddress(value));
    if (status.kind === "zero") return render("The zero address cannot own anything.", "error");
    if (status.kind === "eoa") return render("EOA — signs with a private key.");
    if (status.kind === "safe") {
      const count = status.owners?.length ?? 0;
      return render(`Safe — ${count} owner${count === 1 ? "" : "s"}, threshold ${status.threshold}. Ownership actions run through its signers.`);
    }
    return render("Contract — not a Safe; make sure it can act as an owner.", "error");
  } catch {
    return render("Owner address not reachable on this network.", "error");
  }
}

/** The Safe infrastructure for the current chain (canonical, or URL-param overrides). */
function resolveSafeAddresses(): SafeDeploymentAddresses {
  if (currentSafeAddresses) return currentSafeAddresses;
  const chain = chainId ?? DEFAULT_CHAIN_ID;
  const resolved = safeAddressesForChain(chain, safeOverridesFromSearch(window.location.search));
  if (!resolved) {
    throw new Error(
      `This chain (${chain}) has no canonical Safe v1.4.1 deployment. Deploy a SafeProxyFactory locally and pass ?safefactory=0x…&safesingleton=0x…&safefallback=0x…`,
    );
  }
  currentSafeAddresses = resolved;
  return resolved;
}

/** Predicts the new Safe's address from the form inputs; needs a read client. */
async function previewSafeAddress(): Promise<Address> {
  const form = formById("deploy-form");
  const addresses = resolveSafeAddresses();
  const client = readClient;
  if (!client) throw new Error("Connect to a network before creating a Safe.");
  const owners = parseSafeOwners(getTextarea(form, "safeOwners"));
  const threshold = Number(getInput(form, "safeThreshold"));
  if (!Number.isSafeInteger(threshold) || threshold < 1 || threshold > owners.length) {
    throw new Error(`Threshold must be between 1 and the number of owners (${owners.length}).`);
  }
  const saltNonce = parseUint(getInput(form, "safeSaltNonce"), "Salt nonce");
  const initializer = buildSafeSetupInitializer(owners, threshold, addresses.fallbackHandler);
  const proxyCreationCode = await client.readContract({
    address: addresses.proxyFactory,
    abi: [{ name: "proxyCreationCode", type: "function", stateMutability: "pure", inputs: [], outputs: [{ type: "bytes" }] }] as const,
    functionName: "proxyCreationCode",
  }) as Hex;
  return predictSafeAddress(addresses.proxyFactory, addresses.singleton, proxyCreationCode, initializer, saltNonce);
}

function parseSafeOwners(value: string): Address[] {
  const parts = value.split(/[\s,]+/).filter(Boolean);
  if (parts.length === 0) throw new Error("Enter at least one Safe owner address.");
  const owners = parts.map((part, index) => parseAddress(part, `Safe owner ${index + 1}`));
  return [...new Set(owners.map((a) => a.toLowerCase() as Address))].map((a) => getAddress(a));
}

/** Deploys the Safe via SafeProxyFactory.createProxyWithNonce and adopts it as owner. */
async function createSafeFromPanel(): Promise<void> {
  const addresses = resolveSafeAddresses();
  if (!provider || !walletClient || !account) throw new Error("Connect a wallet before creating a Safe.");
  const form = formById("deploy-form");
  const owners = parseSafeOwners(getTextarea(form, "safeOwners"));
  const threshold = Number(getInput(form, "safeThreshold"));
  if (!Number.isSafeInteger(threshold) || threshold < 1 || threshold > owners.length) {
    throw new Error(`Threshold must be between 1 and the number of owners (${owners.length}).`);
  }
  const saltNonce = parseUint(getInput(form, "safeSaltNonce"), "Salt nonce");
  const initializer = buildSafeSetupInitializer(owners, threshold, addresses.fallbackHandler);
  const callData = buildCreateSafeCalldata(addresses.singleton, initializer, saltNonce);
  const client = readClient;
  if (!client) throw new Error("Connect to a network before creating a Safe.");
  const proxyCreationCode = await client.readContract({
    address: addresses.proxyFactory,
    abi: [{ name: "proxyCreationCode", type: "function", stateMutability: "pure", inputs: [], outputs: [{ type: "bytes" }] }] as const,
    functionName: "proxyCreationCode",
  }) as Hex;
  const predicted = predictSafeAddress(addresses.proxyFactory, addresses.singleton, proxyCreationCode, initializer, saltNonce);
  const hash = await walletClient.sendTransaction({
    account,
    chain: chainId !== undefined ? getSupportedChain(chainId) : undefined,
    to: addresses.proxyFactory,
    data: callData,
  });
  setStatus(`Safe creation submitted: ${shortenAddress(hash, 10)}`, "info");
  await client.waitForTransactionReceipt({ hash });
  const ownerInput = form.elements.namedItem("owner");
  if (ownerInput instanceof HTMLInputElement) ownerInput.value = predicted;
  byId<HTMLOutputElement>("safe-predicted").textContent = `Safe deployed at ${predicted} — set as owner.`;
  setStatus(`Safe created at ${predicted} and set as the deployment owner.`, "success");
  addActivity(`Safe ${predicted} created (owners: ${owners.length}, threshold: ${threshold})`, "success");
  void classifyDeployOwner();
  updateDeployPreview();
}

/** Wires owner classification and the Safe-creation flow into the deploy form. */
function attachSafeOwnershipHandlers(): void {
  const form = formById("deploy-form");
  const ownerInput = form.elements.namedItem("owner");
  if (ownerInput instanceof HTMLInputElement) ownerInput.addEventListener("input", () => void classifyDeployOwner());

  // Live predicted-address preview while the Safe parameters change.
  const previewOutput = byId<HTMLOutputElement>("safe-predicted");
  let previewToken = 0;
  const preview = async () => {
    const token = ++previewToken;
    const ownersField = form.elements.namedItem("safeOwners");
    const owners = ownersField instanceof HTMLTextAreaElement ? ownersField.value : "";
    if (!owners.trim()) {
      previewOutput.textContent = "";
      return;
    }
    try {
      const predicted = await previewSafeAddress();
      if (token === previewToken) previewOutput.textContent = `Predicted Safe address: ${predicted}`;
    } catch (error) {
      // Preview failures are non-fatal; show the reason but let the user continue.
      if (token === previewToken) previewOutput.textContent = getErrorMessage(error);
    }
  };
  for (const name of ["safeOwners", "safeThreshold", "safeSaltNonce"]) {
    const field = form.elements.namedItem(name);
    if (field instanceof HTMLElement) field.addEventListener("input", () => void preview());
  }

  const createButton = byId<HTMLButtonElement>("create-safe-button");
  createButton.addEventListener("click", async () => {
    createButton.disabled = true;
    try {
      await createSafeFromPanel();
    } catch (error) {
      const message = getErrorMessage(error);
      byId<HTMLOutputElement>("safe-predicted").textContent = message;
      setStatus(message, "error");
    }
    createButton.disabled = false;
  });
}

type DeployGasReport = {
  generatedAt: string;
  chains: Array<{
    name: string;
    chainId: number;
    legacy: { fresh: { gas: number; native: string } };
    modular: {
      fresh: { gas: number; native: string };
      minimal: { fresh: { gas: number; native: string } };
    };
  }>;
};

let deployGasReport: DeployGasReport | undefined;

/** Loads the committed estimator output (estimate-gas.sh) for the deploy panel hint. */
async function loadDeployGasReport(): Promise<void> {
  try {
    const response = await fetch("/deploy-gas.json");
    if (response.ok) deployGasReport = await response.json() as DeployGasReport;
  } catch {
    deployGasReport = undefined;
  }
  renderDeployEstimate();
}

function renderDeployEstimate(): void {
  const element = byId<HTMLElement>("deploy-estimate");
  const chain = deployGasReport?.chains.find((entry) => entry.chainId === (chainId ?? selectedChainId));
  if (!deployGasReport || !chain) {
    element.textContent = "";
    return;
  }
  element.textContent =
    `Measured ${deployGasReport.generatedAt}: fresh deploy ≈ ${chain.legacy.fresh.native} ETH (legacy) / ${chain.modular.fresh.native} ETH (modular full) / ${chain.modular.minimal.fresh.native} ETH (modular minimal). Reusing an existing permissionless deployment costs 0 deployment gas.`;
}

async function refreshCreateXAvailability(): Promise<void> {
  const client = readClient;
  createXAvailable = undefined;
  if (client) {
    try {
      const code = await client.getCode({ address: CREATEX_ADDRESS });
      createXAvailable = Boolean(code && code !== "0x");
    } catch {
      createXAvailable = undefined;
    }
  }
  const mode = byId<HTMLElement>("deploy-mode");
  const explainer = byId<HTMLElement>("deploy-explainer");
  if (createXAvailable) {
    mode.textContent = "CreateX available · deterministic";
    explainer.textContent = "CreateX is available. With the Forge defaults and this owner, the predicted address matches script/Deploy.s.sol.";
  } else if (createXAvailable === false) {
    mode.textContent = "Direct CREATE fallback";
    explainer.textContent = "CreateX is not deployed on this network (normal for Anvil); the wallet will deploy the same Forge bytecode directly.";
  } else {
    mode.textContent = "Unable to check CreateX";
    explainer.textContent = "The network RPC could not confirm CreateX. Deployment is disabled until that check succeeds.";
  }
  renderPrivacyGate();
  updateDeployControls();
}

/** Private deployment is offered only where RAILGUN exists (not Optimism). */
function renderPrivacyGate(): void {
  const select = byId<HTMLSelectElement>("deploy-execution-mode");
  const help = byId<HTMLElement>("deploy-privacy-help");
  const supported = isPrivacySupported(chainId);
  for (const value of ["railgun", "railgun-full"]) {
    const option = select.querySelector<HTMLOptionElement>(`option[value=${value}]`);
    if (option) option.disabled = !supported;
  }
  if (!supported && select.value !== "direct") select.value = "direct";
  help.hidden = supported;
  help.textContent = supported
    ? ""
    : "Private deployment is unavailable on this network (RAILGUN covers Ethereum, BNB Chain, Polygon, Arbitrum and Base — not Optimism).";
}

function renderDeploymentResult(result: DeploymentResult): void {
  const output = byId<HTMLOutputElement>("deploy-result");
  output.replaceChildren();
  const addressLine = document.createElement("span");
  addressLine.textContent = `Address: ${result.address}`;
  const transactionLine = document.createElement("span");
  transactionLine.textContent = `Transaction: ${result.hash}`;
  const methodLine = document.createElement("span");
  methodLine.textContent = result.viaCreateX ? "Method: CreateX deployCreate2" : "Method: direct contract creation";
  output.append(addressLine, transactionLine, methodLine);

  const useButton = byId<HTMLButtonElement>("use-deployment-button");
  useButton.disabled = false;
  const verifyButton = byId<HTMLButtonElement>("verify-button");
  verifyButton.disabled = result.chainId !== chainId || !SOURCIFY_CHAIN_IDS.has(chainId ?? 0);
}

async function verifyDeployment(): Promise<void> {
  const result = lastDeployment;
  const verifyButton = byId<HTMLButtonElement>("verify-button");
  const output = byId<HTMLOutputElement>("verify-result");
  if (!result || !chainId || result.chainId !== chainId || !SOURCIFY_CHAIN_IDS.has(chainId)) {
    output.textContent = result && result.chainId !== chainId
      ? `Switch back to chain ${result.chainId} to verify this deployment.`
      : "Sourcify does not support this network or no deployment is available.";
    return;
  }

  verifyButton.disabled = true;
  output.textContent = "Submitting source files to Sourcify…";
  try {
    const response = await fetch("/token-verify.json");
    if (!response.ok) throw new Error("Verification build data is unavailable; run npm run build first.");
    const stdJsonInput = await response.json();
    const body: Record<string, unknown> = {
      stdJsonInput,
      compilerVersion: TOKEN_COMPILER_VERSION,
      contractIdentifier: TOKEN_CONTRACT_IDENTIFIER,
    };
    // A CreateX transaction wraps the creation bytecode, so let Sourcify find it
    // from the deployed address instead of treating the wrapper call as creation code.
    if (!result.viaCreateX) body.creationTransactionHash = result.hash;

    const submission = await fetch(`https://sourcify.dev/server/v2/verify/${chainId}/${result.address}`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(body),
    });
    const submitted = await submission.json() as { verificationId?: string; message?: string; error?: string };
    if (!submission.ok || !submitted.verificationId) {
      throw new Error(submitted.message ?? submitted.error ?? "Sourcify rejected the verification request.");
    }

    output.textContent = `Verification submitted (${submitted.verificationId}). Checking result…`;
    for (let attempt = 0; attempt < 10; attempt += 1) {
      await new Promise((resolve) => window.setTimeout(resolve, 2_000));
      const statusResponse = await fetch(`https://sourcify.dev/server/v2/verify/${submitted.verificationId}`);
      const status = await statusResponse.json() as {
        status?: string;
        jobStatus?: string;
        error?: string;
        message?: string;
        contract?: { match?: string };
      };
      if (!statusResponse.ok) throw new Error(status.message ?? status.error ?? "Unable to read Sourcify status.");
      const state = status.status ?? status.jobStatus ?? "pending";
      const match = status.contract?.match;
      if (match) {
        output.textContent = `Sourcify result: ${match}.`;
        setStatus(`Source verification completed: ${match}.`, "success");
        return;
      }
      if (/fail|error|rejected/i.test(state)) throw new Error(status.message ?? status.error ?? `Sourcify ${state}.`);
    }
    output.textContent = `Verification is still processing. Ticket: ${submitted.verificationId}`;
  } catch (error) {
    output.textContent = getErrorMessage(error);
    setStatus(`Verification unavailable: ${getErrorMessage(error)}`, "warning");
  } finally {
    verifyButton.disabled = !lastDeployment || lastDeployment.chainId !== chainId || !SOURCIFY_CHAIN_IDS.has(chainId ?? 0);
  }
}

type RelayQuote = {
  steps?: Array<{
    id?: string;
    kind?: string;
    items?: Array<{
      status?: string;
      data?: {
        from?: string;
        to?: string;
        data?: string;
        value?: string;
        chainId?: number | string;
      };
    }>;
  }>;
  details?: { currencyIn?: { amount?: string } };
  fees?: { gas?: { amount?: string } };
  message?: string;
  error?: string;
};

type DeploymentCall = { to?: Address; data: Hex };

const RELAY_POLL_MS = 5_000;
const RELAY_WAIT_MS = 20 * 60_000;
const GAS_BUFFER_WEI = 100_000_000_000_000n;

async function requestRelayQuote(
  originChainId: number,
  destinationChainId: number,
  sender: Address,
  destinationAmount: bigint,
): Promise<RelayQuote> {
  if (!RELAY_API_KEY) {
    throw new Error("Automatic Relay top-ups require VITE_RELAY_API_KEY in the frontend build.");
  }
  const response = await fetch(`${RELAY_API_URL}/quote/v2`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-api-key": RELAY_API_KEY },
    body: JSON.stringify({
      user: sender,
      recipient: sender,
      originChainId,
      destinationChainId,
      originCurrency: zeroAddress,
      destinationCurrency: zeroAddress,
      tradeType: "EXACT_OUTPUT",
      amount: destinationAmount.toString(),
    }),
  });
  const quote = await response.json() as RelayQuote;
  if (!response.ok) throw new Error(quote.message ?? quote.error ?? "Relay could not quote the gas swap.");
  if (!quote.steps?.length) throw new Error("Relay returned no executable swap steps.");
  return quote;
}

function relayAmount(quote: RelayQuote): bigint {
  const amount = quote.details?.currencyIn?.amount;
  if (!amount || !/^\d+$/.test(amount)) throw new Error("Relay returned no valid source amount.");
  return BigInt(amount);
}

async function findRelayFunding(
  targetChainId: number,
  destinationAmount: bigint,
  sender: Address,
): Promise<{ quote: RelayQuote; originChainId: number }> {
  const candidates = (await Promise.all(SUPPORTED_CHAINS.filter((chain) => chain.id !== targetChainId).map(async (chain) => {
    const client = createReadClient(chain.id);
    if (!client) return undefined;
    try {
      return { chain, balance: await client.getBalance({ address: sender }) };
    } catch {
      return undefined;
    }
  }))).filter((candidate): candidate is { chain: typeof SUPPORTED_CHAINS[number]; balance: bigint } => candidate !== undefined)
    .sort((left, right) => (left.balance < right.balance ? 1 : left.balance > right.balance ? -1 : 0));

  let lastError: unknown;
  for (const candidate of candidates) {
    if (candidate.balance === 0n) continue;
    try {
      const quote = await requestRelayQuote(candidate.chain.id, targetChainId, sender, destinationAmount);
      const sourceAmount = relayAmount(quote);
      const sourceGas = BigInt(quote.fees?.gas?.amount ?? "0");
      if (sourceAmount + sourceGas + GAS_BUFFER_WEI > candidate.balance) {
        lastError = new Error(`The wallet has insufficient source gas on ${candidate.chain.name}.`);
        continue;
      }
      return { quote, originChainId: candidate.chain.id };
    } catch (error) {
      lastError = error;
    }
  }

  const detail = lastError instanceof Error ? ` ${lastError.message}` : "";
  throw new Error(`No funded source chain could perform the Relay gas swap.${detail}`);
}

async function executeRelayFunding(
  quote: RelayQuote,
  originChainId: number,
  targetChainId: number,
  targetClient: ReadClient,
  targetBalanceRequired: bigint,
  sender: Address,
): Promise<void> {
  try {
    if (chainId !== originChainId) await switchToChain(originChainId);
    for (const step of quote.steps ?? []) {
      if (step.kind && step.kind !== "transaction") {
        throw new Error(`Relay requires an unsupported ${step.kind} approval/signature step.`);
      }
      for (const item of step.items ?? []) {
        if (/success|complete/i.test(item.status ?? "")) continue;
        const data = item.data;
        if (!data?.to) throw new Error("Relay returned an incomplete transaction step.");
        const stepChainId = Number(data.chainId ?? originChainId);
        const stepChain = getSupportedChain(stepChainId);
        if (!stepChain) throw new Error(`Relay selected unsupported chain ${stepChainId}.`);
        if (chainId !== stepChainId) await switchToChain(stepChainId);
        if (!walletClient || !account || !sameAddress(account, sender)) {
          throw new Error("The wallet account changed while preparing the Relay gas swap.");
        }
        if (data.from && !sameAddress(data.from, sender)) {
          throw new Error("Relay returned a transaction for a different wallet.");
        }
        const hash = await walletClient.sendTransaction({
          account: sender,
          chain: stepChain,
          to: parseAddress(data.to, "Relay transaction target"),
          data: parseBytes(data.data ?? "0x", "Relay transaction data"),
          value: BigInt(data.value ?? "0"),
        });
        setStatus(`Relay gas swap submitted: ${shortenAddress(hash, 10)}`, "info");
        addActivity(`Relay gas swap submitted (${shortenAddress(hash, 10)})`, "info");
        await waitForTransaction(hash, readClient);
      }
    }

    const started = Date.now();
    while (Date.now() - started < RELAY_WAIT_MS) {
      const balance = await targetClient.getBalance({ address: sender });
      if (balance >= targetBalanceRequired) return;
      setStatus(`Waiting for Relay to deliver target gas (${formatUnits(balance, 18)} ETH received).`, "info");
      await new Promise((resolve) => window.setTimeout(resolve, RELAY_POLL_MS));
    }
    throw new Error("Relay gas swap timed out before the target balance was funded.");
  } finally {
    if (chainId !== targetChainId) await switchToChain(targetChainId);
  }
}

async function ensureDeploymentGas(targetChainId: number, deploymentCall: DeploymentCall): Promise<void> {
  const sender = account;
  const targetChain = getSupportedChain(targetChainId);
  if (!sender || !targetChain) throw new Error("A supported target chain and wallet are required.");
  const targetClient = createReadClient(targetChainId);
  if (!targetClient) throw new Error("The target network has no readable RPC client.");

  const gasEstimate = await targetClient.estimateGas({ account: sender, to: deploymentCall.to, data: deploymentCall.data });
  const gasPrice = await targetClient.getGasPrice();
  const estimatedCost = gasEstimate * gasPrice;
  const requiredBalance = estimatedCost + estimatedCost / 5n + GAS_BUFFER_WEI;
  const balance = await targetClient.getBalance({ address: sender });
  if (balance >= requiredBalance) return;

  const shortfall = requiredBalance - balance;
  setStatus(`Target gas is short by ${formatUnits(shortfall, 18)} ETH; requesting an automatic Relay swap.`, "info");
  addActivity(`Target gas shortfall detected on ${targetChain.name}; requesting Relay funding.`, "info");
  const funding = await findRelayFunding(targetChainId, shortfall, sender);
  await executeRelayFunding(funding.quote, funding.originChainId, targetChainId, targetClient, requiredBalance, sender);
  setStatus("Relay delivered target gas; continuing deployment.", "success");
  addActivity("Relay delivered enough target gas for deployment.", "success");
}

async function deployPrimedForwarder(
  creationCode: Hex,
  config: Hex,
  proxySalt: Hex,
  targetChain: ReturnType<typeof getSupportedChain> & object,
  label: string,
): Promise<{ address: Address; hash: Hash }> {
  if (!walletClient || !account) throw new Error("Connect a wallet before deploying.");
  const client = readClient;
  if (!client) throw new Error("The selected network has no readable RPC client.");
  const proxyInit: Hex = concat([
    PRIMED_FORWARDER_CREATION_BYTECODE,
    encodeAbiParameters([{ type: "address" }], [account]),
  ]);

  // 1. The primed forwarder: vanilla CREATE2 with constant initcode (per deployer), so
  // the user-facing address is identical on every chain.
  let proxyAddress: Address | undefined;
  if (createXAvailable) {
    proxyAddress = predictCreateXAddress(proxyInit, proxySalt);
    const existing = await client.getCode({ address: proxyAddress });
    if (!existing || existing === "0x") {
      const call: DeploymentCall = {
        to: CREATEX_ADDRESS,
        data: encodeFunctionData({ abi: createXAbi, functionName: "deployCreate2", args: [proxySalt, proxyInit] }),
      };
      await ensureDeploymentGas(targetChain.id, call);
      const hash = await walletClient.writeContract({
        address: CREATEX_ADDRESS, abi: createXAbi, functionName: "deployCreate2",
        args: [proxySalt, proxyInit], account, chain: targetChain,
      });
      setStatus(`${label} proxy submitted: ${shortenAddress(hash, 10)}`, "info");
      await waitForTransaction(hash, client);
    }
  } else {
    const call: DeploymentCall = { data: proxyInit };
    await ensureDeploymentGas(targetChain.id, call);
    const hash = await walletClient.sendTransaction({ account, data: proxyInit, chain: targetChain });
    setStatus(`${label} proxy submitted: ${shortenAddress(hash, 10)}`, "info");
    const receipt = await client.waitForTransactionReceipt({ hash });
    if (receipt.status === "reverted") throw new Error(`The ${label} proxy deployment was reverted.`);
    if (!receipt.contractAddress) throw new Error(`The ${label} proxy receipt had no contract address.`);
    proxyAddress = receipt.contractAddress;
  }

  // 2. Prime: the proxy CREATEs the implementation itself with the chain-specific
  // (WETH) and user (owner/authority, brand) configuration.
  const primed = await client.readContract({
    address: proxyAddress, abi: primedForwarderAbi, functionName: "primed",
  }).catch(() => false);
  if (primed) throw new Error(`A ${label} is already deployed at ${proxyAddress}.`);
  const call: DeploymentCall = {
    to: proxyAddress,
    data: encodeFunctionData({ abi: primedForwarderAbi, functionName: "prime", args: [creationCode, config] }),
  };
  await ensureDeploymentGas(targetChain.id, call);
  if (!walletClient || !account || chainId !== targetChain.id) {
    throw new Error("The wallet changed networks while funding deployment gas.");
  }
  const hash = await walletClient.writeContract({
    address: proxyAddress, abi: primedForwarderAbi, functionName: "prime",
    args: [creationCode, config], account, chain: targetChain,
  });
  setStatus(`${label} priming submitted: ${shortenAddress(hash, 10)}`, "info");
  const receipt = await client.waitForTransactionReceipt({ hash });
  if (receipt.status === "reverted") throw new Error(`The ${label} priming was reverted.`);
  const code = await client.getCode({ address: proxyAddress });
  if (!code || code === "0x") throw new Error("The primed proxy has no code.");
  return { address: proxyAddress, hash };
}

async function deployModularFromWallet(
  owner: Address,
  name: string,
  symbol: string,
  saltText: string,
  perChain: boolean,
  targetChain: ReturnType<typeof getSupportedChain> & object,
): Promise<void> {
  if (!walletClient || !account) throw new Error("Connect a wallet before deploying.");
  // OwnedAuthority is constructorless: bare creation code → the canonical shared
  // address, so every deployment reuses the one existing authority module.
  const authorityInit = OWNED_AUTHORITY_CREATION_BYTECODE;
  const client = readClient;
  if (!client) throw new Error("The selected network has no readable RPC client.");
  const weth = wethForChain(targetChain.id);

  let authority: Address | undefined;
  if (createXAvailable) {
    authority = predictCreateXAddress(authorityInit, AUTHORITY_SALT);
    const existing = await client.getCode({ address: authority });
    if (!existing || existing === "0x") {
      const call: DeploymentCall = {
        to: CREATEX_ADDRESS,
        data: encodeFunctionData({ abi: createXAbi, functionName: "deployCreate2", args: [AUTHORITY_SALT, authorityInit] }),
      };
      await ensureDeploymentGas(targetChain.id, call);
      const hash = await walletClient.writeContract({
        address: CREATEX_ADDRESS,
        abi: createXAbi,
        functionName: "deployCreate2",
        args: [AUTHORITY_SALT, authorityInit],
        account,
        chain: targetChain,
      });
      setStatus(`Authority module submitted: ${shortenAddress(hash, 10)}`, "info");
      await waitForTransaction(hash, client);
    }
  } else {
    const call: DeploymentCall = { data: authorityInit };
    await ensureDeploymentGas(targetChain.id, call);
    const hash = await walletClient.sendTransaction({ account, data: authorityInit, chain: targetChain });
    setStatus(`Authority module submitted: ${shortenAddress(hash, 10)})`, "info");
    const receipt = await client.waitForTransactionReceipt({ hash });
    if (receipt.status === "reverted") throw new Error("The authority deployment was reverted.");
    if (!receipt.contractAddress) throw new Error("The authority receipt had no contract address.");
    authority = receipt.contractAddress;
  }

  const config = encodeAbiParameters(
    [
      { type: "address" }, { type: "bytes" }, { type: "address" },
      { type: "string" }, { type: "string" }, { type: "address" },
    ],
    [authority, encodeAbiParameters([{ type: "address" }], [owner]), owner, name, symbol, weth],
  );
  const proxySalt = proxySaltFor({ salt: saltText, name, symbol }, "modular-core");
  const { address, hash } = await deployPrimedForwarder(
    MODULAR_CORE_CREATION_BYTECODE, config, proxySalt, targetChain, "modular core",
  );

  lastDeployment = { address, hash, chainId: chainId ?? targetChain.id, viaCreateX: Boolean(createXAvailable) };
  renderDeploymentResult(lastDeployment);
  setStatus("Modular core deployment confirmed.", "success");
  addActivity(`Modular core deployed at ${shortenAddress(address)} (authority ${shortenAddress(authority)})`, "success");
}

async function deployFromWallet(form: HTMLFormElement): Promise<void> {
  const targetChain = getSupportedChain(chainId);
  if (!walletClient || !account || !targetChain) {
    throw new Error("Connect a wallet on a supported network before deploying.");
  }
  const owner = parseAddress(getInput(form, "owner"), "Owner");
  const saltText = getInput(form, "salt");
  const name = getInput(form, "name");
  const symbol = getInput(form, "symbol");
  if (createXAvailable === undefined) {
    throw new Error("CreateX availability has not been confirmed by the selected network.");
  }

  const topologyField = form.elements.namedItem("topology");
  const modular = topologyField instanceof HTMLSelectElement && topologyField.value === "modular";
  const perChainField = form.elements.namedItem("perchain");
  const perChain = perChainField instanceof HTMLInputElement && perChainField.checked;

  // Privacy mode: RAILGUN funds an ephemeral deployer, and the unchanged
  // deployment flow runs from it (same salts, same canonical addresses).
  const modeField = form.elements.namedItem("executionMode");

  // Fully-private mode: Relay Adapt executes the whole batch (deploy + prime
  // with a one-time deployer key's signature) — nothing the user controls
  // appears on-chain; addresses are precomputed before anything is sent.
  if (modeField instanceof HTMLSelectElement && modeField.value === "railgun-full") {
    if (!isPrivacySupported(chainId)) {
      throw new Error("Fully-private deployment is not available on this network (RAILGUN covers Ethereum, BNB Chain, Polygon, Arbitrum and Base).");
    }
    if (!provider || !readClient || !walletClient || !account) {
      throw new Error("Connect a wallet before deploying.");
    }
    const rpcUrl = getRpcUrl(targetChain.id);
    if (!rpcUrl) throw new Error("Fully-private deployment needs a configured RPC URL for this network.");
    const deployerKey = generatePrivateKey();
    const weth = perChain ? wethForChain(targetChain.id) : zeroAddress;
    const batch = await buildPrivateDeployBatch({
      name,
      symbol,
      salt: saltText,
      owner,
      weth,
      topology: modular ? "modular" : "legacy",
      deployerKey,
      publicClient: readClient,
    });
    setStatus(`Fully-private deploy: the token will live at ${shortenAddress(batch.proxyAddress)} (precomputed).`, "info");
    const txHashes = await executeFullyPrivateBatch({
      chain: targetChain,
      batch,
      rpcUrl,
      publicClient: readClient,
      walletClient,
      account,
      feeTokenAddress: wethForChain(targetChain.id),
      onStage: (stage: string, phase: string) => setStatus(`RAILGUN ${stage}: ${phase}`, "info"),
    });
    lastDeployment = {
      address: batch.proxyAddress,
      hash: txHashes[txHashes.length - 1] ?? ("0x" as Hash),
      chainId: chainId ?? targetChain.id,
      viaCreateX: true,
    };
    renderDeploymentResult(lastDeployment);
    setStatus("Token deployment confirmed (fully private).", "success");
    addActivity(`Token deployed at ${shortenAddress(batch.proxyAddress)} via RAILGUN Relay Adapt`, "success");
    return;
  }

  if (modeField instanceof HTMLSelectElement && modeField.value === "railgun") {
    if (!isPrivacySupported(chainId)) {
      throw new Error("Private deployment is not available on this network (RAILGUN covers Ethereum, BNB Chain, Polygon, Arbitrum and Base).");
    }
    if (!provider || !readClient) throw new Error("Connect a wallet before deploying.");
    const rpcUrl = getRpcUrl(targetChain.id);
    if (!rpcUrl) throw new Error("Private deployment needs a configured RPC URL for this network.");
    const funding = await resolveRailgunFunding(targetChain, {
      rpcUrl,
      publicClient: readClient,
      walletClient,
      account,
      feeTokenAddress: wethForChain(targetChain.id),
      onStatus: (message) => setStatus(`RAILGUN: ${message}`, "info"),
    });
    const ephemeral = createEphemeralWallet(targetChain, provider);
    const priorClient = walletClient;
    const priorAccount = account;
    setStatus("RAILGUN: funding an ephemeral deployer from the shielded balance…", "info");
    await deployPrivately(
      {
        funding,
        publicClient: readClient as never,
        ephemeral,
        chain: targetChain,
        fundAmount: parseEther("0.01"),
        deploy: async (deployer: Address) => {
          // SAFETY: the ephemeral wallet client is a viem WalletClient keyed by
          // the ephemeral account; WriteClient is the dashboard's alias for
          // the same shape (a write-capable viem client).
          walletClient = ephemeral.walletClient as unknown as WriteClient;
          account = deployer;
          if (modular) {
            await deployModularFromWallet(owner, name, symbol, saltText, perChain, targetChain);
          } else {
            await deployLegacy(owner, name, symbol, saltText, perChain, targetChain);
          }
        },
      },
      (stage: string, phase: string) => setStatus(`RAILGUN ${stage}: ${phase}`, "info"),
    );
    walletClient = priorClient;
    account = priorAccount;
    return;
  }

  if (modular) {
    await deployModularFromWallet(owner, name, symbol, saltText, perChain, targetChain);
    return;
  }
  await deployLegacy(owner, name, symbol, saltText, perChain, targetChain);
}

async function deployLegacy(
  owner: Address,
  name: string,
  symbol: string,
  saltText: string,
  perChain: boolean,
  targetChain: ReturnType<typeof getSupportedChain> & object,
): Promise<void> {

  if (!targetChain) throw new Error("Unsupported chain.");
  // Feature flag: default deployments are byte-identical per chain (no WETH primed).
  const weth = perChain ? wethForChain(targetChain.id) : zeroAddress;
  const config = encodeAbiParameters(
    [{ type: "address" }, { type: "string" }, { type: "string" }, { type: "address" }],
    [owner, name, symbol, weth],
  );
  const proxySalt = proxySaltFor({ salt: saltText, name, symbol }, "token");
  const { address, hash } = await deployPrimedForwarder(
    TOKEN_CREATION_BYTECODE, config, proxySalt, targetChain, "token",
  );

  lastDeployment = { address, hash, chainId: chainId ?? targetChain.id, viaCreateX: Boolean(createXAvailable) };
  renderDeploymentResult(lastDeployment);
  setStatus("Token deployment confirmed.", "success");
  addActivity(`Token deployed at ${shortenAddress(address)}`, "success");
  if (activeContractAddress && !sameAddress(activeContractAddress, address)) {
    addActivity("Use this deployment to point the dashboard at the new token for this session.", "info");
  }
}

function attachDeployHandlers(): void {
  const form = formById("deploy-form");
  const ownerInput = form.elements.namedItem("owner");
  if (ownerInput instanceof HTMLInputElement && account) ownerInput.value = account;
  const urlConfig = deploymentConfigFromSearch(window.location.search);
  const saltInput = form.elements.namedItem("salt");
  const nameInput = form.elements.namedItem("name");
  const symbolInput = form.elements.namedItem("symbol");
  const perChainInput = form.elements.namedItem("perchain");
  if (perChainInput instanceof HTMLInputElement) perChainInput.checked = urlConfig.perChain === true;
  if (saltInput instanceof HTMLInputElement) saltInput.value = urlConfig.salt;
  if (nameInput instanceof HTMLInputElement) nameInput.value = urlConfig.name;
  if (symbolInput instanceof HTMLInputElement) symbolInput.value = urlConfig.symbol;
  for (const name of ["owner", "salt", "name", "symbol"]) {
    const field = form.elements.namedItem(name);
    if (field instanceof HTMLInputElement) field.addEventListener("input", updateDeployPreview);
  }
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    const submit = form.querySelector<HTMLButtonElement>("button[type=submit]");
    if (submit) submit.disabled = true;
    try {
      await deployFromWallet(form);
    } catch (error) {
      const message = getErrorMessage(error);
      setStatus(message, "error");
      addActivity(`Token deployment failed: ${message}`, "error");
    } finally {
      updateDeployControls();
    }
  });

  byId<HTMLButtonElement>("use-deployment-button").addEventListener("click", async () => {
    if (!lastDeployment) return;
    setActiveContract(lastDeployment.address);
    setStatus("Dashboard now uses this deployment for the current session.", "success");
    addActivity(`Using token ${shortenAddress(lastDeployment.address)}`, "success");
    await refreshContractState();
  });
  byId<HTMLButtonElement>("verify-button").addEventListener("click", () => void verifyDeployment());
}

function updateFormAvailability(): void {
  const canWrite = Boolean(activeContractAddress && walletClient && account && contractStateReady && getSupportedChain(chainId));
  document.querySelectorAll<HTMLFormElement>("[data-write-form]").forEach((form) => {
    form.querySelectorAll<HTMLInputElement>("input").forEach((input) => {
      input.disabled = !canWrite || (input.name === "gasAmount" && !getCheckbox(form, "payGas"));
    });
    const button = form.querySelector<HTMLButtonElement>("button[type=submit]");
    if (button) button.disabled = !canWrite;
  });

  const canRead = Boolean(activeContractAddress && readClient);
  document.querySelectorAll<HTMLFormElement>("[data-read-form]").forEach((form) => {
    form.querySelectorAll<HTMLInputElement>("input").forEach((input) => {
      input.disabled = !canRead;
    });
    const button = form.querySelector<HTMLButtonElement>("button[type=submit]");
    if (button) button.disabled = !canRead;
  });
}

function renderNetworkOptions(): void {
  const activeChain = account ? getSupportedChain(chainId)?.id : selectedChainId;
  networkSelect.replaceChildren();

  if (account && chainId !== undefined && !getSupportedChain(chainId)) {
    const unsupported = document.createElement("option");
    unsupported.value = "";
    unsupported.textContent = `Unsupported chain ${chainId}`;
    unsupported.selected = true;
    networkSelect.append(unsupported);
  }

  for (const chain of SUPPORTED_CHAINS) {
    const option = document.createElement("option");
    option.value = String(chain.id);
    option.textContent = `${chain.name} · ${chain.id}`;
    option.selected = chain.id === activeChain;
    networkSelect.append(option);
  }
}

function renderConnection(): void {
  renderNetworkOptions();
  const activeChain = getSupportedChain(chainId);
  if (account) {
    connectButton.textContent = `Connected ${shortenAddress(account)}`;
    connectButton.title = "Reconnect or choose another account";
    networkPill.textContent = activeChain ? activeChain.name : `Unsupported chain ${chainId}`;
    setText("account-address", shortenAddress(account));
    setTitle("account-address", account);
  } else {
    connectButton.textContent = "Connect wallet";
    connectButton.title = "Connect a browser wallet";
    networkPill.textContent = `Viewing ${getSupportedChain(selectedChainId)?.name ?? "deployed network"}`;
    setText("account-address", "No wallet connected");
    setTitle("account-address", "");
    setText("account-balance", "—");
  }

  if (account && !activeChain) {
    setNotice(chainNotice, `This wallet is on chain ${chainId}, which is not one of the deployed networks. Choose a network above to switch.`, "warning");
    networkPill.classList.add("network-wrong");
  } else {
    setNotice(chainNotice, undefined);
    networkPill.classList.remove("network-wrong");
  }
  updateFormAvailability();
}

function renderOwnerActions(): void {
  const isLegacyAdmin = Boolean(
    topology !== "modular" && account && getSupportedChain(chainId) && ownerAddress && sameAddress(account, ownerAddress),
  );
  const isModularAdmin = Boolean(topology === "modular" && account && getSupportedChain(chainId) && authorityAuthorized);
  const isAdmin = isLegacyAdmin || isModularAdmin;

  for (const element of document.querySelectorAll<HTMLElement>("[data-legacy-only]")) {
    element.classList.toggle("hidden", topology === "modular");
  }
  for (const element of document.querySelectorAll<HTMLElement>("[data-modular-only]")) {
    element.classList.toggle("hidden", topology !== "modular");
  }

  if (!isAdmin) {
    ownerPanel.classList.add("hidden");
    if (topology === "modular") {
      setText(
        "owner-status",
        authorityIsNull ? "Permissionless: null authority" : "Connected wallet is not authorized by the authority module",
      );
    } else {
      setText("owner-status", ownerAddress ? "Connected wallet is not the owner" : "Ownership is checked on-chain");
    }
    return;
  }

  if (!ownerPanelIsRendered) {
    attachOwnerHandlers();
    ownerPanelIsRendered = true;
  }
  ownerPanel.classList.remove("hidden");
  // In modular mode the authority summary (mode, finalized, bridge) stays visible;
  // the admin panel's own badge carries the authorization state.
  if (topology !== "modular") setText("owner-status", "Connected wallet is the owner");
}

const ADD_MARGIN_SELECTOR: Hex = "0x0a3b0a4f";

async function discoverBridge(client: ReadClient, core: Address): Promise<Address | undefined> {
  try {
    // Forwarded proxies emit events from the implementation, not the user-facing
    // address: read implementation() and query logs there too.
    const eventSources = [core];
    const impl = await client
      .readContract({ address: core, abi: primedForwarderAbi, functionName: "implementation" })
      .catch(() => undefined);
    if (impl && impl !== zeroAddress && !sameAddress(impl, core)) eventSources.push(impl);
    const logs = await client.getLogs({
      address: eventSources,
      event: {
        type: "event",
        name: "ModuleRegistered",
        inputs: [
          { name: "module", type: "address", indexed: true },
          { name: "capabilities", type: "uint256", indexed: false },
        ],
      } as const,
      fromBlock: 0n,
    });
    for (const log of logs) {
      const module = log.args.module;
      if (!module) continue;
      try {
        const capabilities = await client.readContract({
          address: core,
          abi: modularCoreAbi,
          functionName: "moduleCapabilities",
          args: [module],
        });
        if ((capabilities & 2n) !== 0n) return module;
      } catch {
        // module no longer readable; keep scanning
      }
    }
  } catch {
    // log queries unsupported; bridge stays undiscovered
  }
  return undefined;
}

async function refreshContractState(): Promise<void> {
  const generation = ++refreshGeneration;
  contractStateReady = false;
  // Never retain admin privileges while an account/network change is being read.
  // The admin panel stays hidden until authorization has succeeded for this state.
  ownerAddress = undefined;
  topology = undefined;
  authorityAddress = undefined;
  authorityOwner = undefined;
  moduleSetFinalized = false;
  bridgeAddress = undefined;
  authorityAuthorized = false;
  authorityIsNull = false;
  renderConnection();
  renderOwnerActions();
  if (!activeContractAddress || !readClient) {
    updateFormAvailability();
    return;
  }

  const client = readClient;
  const address = activeContractAddress;
  const results = await Promise.allSettled([
    client.readContract({ address, abi: tokenAbi, functionName: "name" }),
    client.readContract({ address, abi: tokenAbi, functionName: "symbol" }),
    client.readContract({ address, abi: tokenAbi, functionName: "decimals" }),
    client.readContract({ address, abi: tokenAbi, functionName: "totalSupply" }),
    client.readContract({ address, abi: tokenAbi, functionName: "owner" }),
    client.readContract({ address, abi: modularCoreAbi, functionName: "authority" }),
    account
      ? client.readContract({ address, abi: tokenAbi, functionName: "balanceOf", args: [account] })
      : Promise.resolve(undefined),
  ]);

  if (generation !== refreshGeneration) return;

  const valueAt = <T,>(index: number): T | undefined => {
    const result = results[index];
    return result?.status === "fulfilled" ? (result.value as T) : undefined;
  };

  const name = valueAt<string>(0);
  const symbol = valueAt<string>(1);
  const decimals = valueAt<number | bigint>(2);
  const totalSupply = valueAt<bigint>(3);
  const chainOwner = valueAt<Address>(4);
  const chainAuthority = valueAt<Address>(5);
  const balance = valueAt<bigint>(6);

  if (name) tokenName = name;
  if (symbol) tokenSymbol = symbol;
  if (decimals !== undefined) {
    tokenDecimals = Number(decimals);
    contractStateReady = true;
  }

  topology = chainAuthority ? "modular" : "legacy";
  ownerAddress = chainOwner;
  authorityAddress = chainAuthority;

  if (chainAuthority) {
    const modularResults = await Promise.allSettled([
      client.readContract({ address, abi: modularCoreAbi, functionName: "moduleSetFinalized" }),
      client.readContract({ address: chainAuthority, abi: authorityAbi, functionName: "ownerOf", args: [address] }),
      account
        ? client.readContract({
            address: chainAuthority,
            abi: authorityAbi,
            functionName: "isAuthorized",
            args: [address, account, ADD_MARGIN_SELECTOR, encodeFunctionData({ abi: modularCoreAbi, functionName: "addMargin", args: [zeroAddress, 0n] })],
          })
        : Promise.resolve(false),
      discoverBridge(client, address),
      client.readContract({ address: chainAuthority, abi: authorityAbi, functionName: "isNullAuthority" }),
    ]);
    if (generation !== refreshGeneration) return;
    const modularValueAt = <T,>(index: number): T | undefined => {
      const result = modularResults[index];
      return result?.status === "fulfilled" ? (result.value as T) : undefined;
    };
    moduleSetFinalized = modularValueAt<boolean>(0) ?? false;
    authorityOwner = modularValueAt<Address>(1);
    authorityAuthorized = modularValueAt<boolean>(2) ?? false;
    bridgeAddress = modularValueAt<Address | undefined>(3);
    authorityIsNull = modularValueAt<boolean>(4) === true;
  }

  setText("brand-name", tokenName);
  setText("token-name", tokenName);
  setText("token-symbol", tokenSymbol);
  setText("token-decimals", `Decimals: ${tokenDecimals}`);
  setText("total-supply", totalSupply === undefined ? "—" : formatTokenAmount(totalSupply));
  if (balance !== undefined) setText("account-balance", `${formatTokenAmount(balance)} ${tokenSymbol}`);
  renderAuthoritySummary();
  renderOwnerActions();
  updateFormAvailability();

  const readFailed = results.slice(0, 5).every((result) => result.status === "rejected");
  if (readFailed) {
    setStatus("Unable to read this contract on the current network.", "warning");
  } else {
    setNotice(configNotice, undefined);
  }
}

function renderAuthoritySummary(): void {
  const label = byId<HTMLElement>("owner-label");
  if (topology === "modular" && authorityAddress) {
    label.textContent = "Authority module";
    setText("owner-address", shortenAddress(authorityAddress));
    setTitle("owner-address", authorityAddress);
    const permissionless = authorityIsNull;
    const mode = permissionless ? "permissionless (null authority)" : authorityOwner ? `owned by ${shortenAddress(authorityOwner)}` : "custom authority";
    const finalized = moduleSetFinalized ? " · module set finalized" : "";
    const bridge = bridgeAddress ? ` · bridge ${shortenAddress(bridgeAddress)}` : "";
    setText("owner-status", `${mode}${finalized}${bridge}`);
    if (authorityOwner && readClient) void describeOwnerIdentity(authorityOwner);
    return;
  }
  label.textContent = "Contract owner";
  if (ownerAddress) {
    setText("owner-address", shortenAddress(ownerAddress));
    setTitle("owner-address", ownerAddress);
    if (readClient) void describeOwnerIdentity(ownerAddress);
  } else {
    setText("owner-address", "Unavailable");
    setTitle("owner-address", "");
  }
}

let ownerIdentityToken = 0;

/** Appends the owner's identity (Safe N-of-M / EOA / other contract) to the owner summary. */
async function describeOwnerIdentity(owner: Address): Promise<void> {
  const token = ++ownerIdentityToken;
  const client = readClient;
  if (!client) return;
  try {
    const status = await classifyOwnerAddress(client, owner);
    if (token !== ownerIdentityToken) return; // superseded by a newer render
    if (status.kind === "safe") {
      const count = status.owners?.length ?? 0;
      setText("owner-status", (getText("owner-status") || "").replace(/ · Safe.*$/, "") + ` · Safe ${count}-of-${status.threshold}`);
    } else if (status.kind === "eoa") {
      setText("owner-status", (getText("owner-status") || "") + " · EOA");
    } else if (status.kind === "contract") {
      setText("owner-status", (getText("owner-status") || "") + " · custom contract");
    }
  } catch {
    // identity enrichment is best-effort
  }
}

function attachReadHandlers(): void {
  formById("balance-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("balance-form");
    const output = byId<HTMLOutputElement>("balance-result");
    try {
      const client = getConfiguredClient();
      const address = parseAddress(getInput(form, "account"), "Account");
      const value = await client.readContract({ address: requireContractAddress(), abi: tokenAbi, functionName: "balanceOf", args: [address] });
      output.textContent = `${formatTokenAmount(value)} ${tokenSymbol} (${value.toString()} base units)`;
    } catch (error) {
      output.textContent = getErrorMessage(error);
    }
  });

  formById("allowance-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("allowance-form");
    const output = byId<HTMLOutputElement>("allowance-result");
    try {
      const client = getConfiguredClient();
      const owner = parseAddress(getInput(form, "owner"), "Token owner");
      const spender = parseAddress(getInput(form, "spender"), "Spender");
      const value = await client.readContract({ address: requireContractAddress(), abi: tokenAbi, functionName: "allowance", args: [owner, spender] });
      output.textContent = `${formatTokenAmount(value)} ${tokenSymbol} (${value.toString()} base units)`;
    } catch (error) {
      output.textContent = getErrorMessage(error);
    }
  });

  formById("link-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("link-form");
    const output = byId<HTMLOutputElement>("link-result");
    try {
      const client = getConfiguredClient();
      const chain = parseBytes(getInput(form, "chain"), "Chain identifier");
      const [gateway, counterpart] = await client.readContract({ address: requireContractAddress(), abi: tokenAbi, functionName: "getLink", args: [chain] });
      output.replaceChildren();
      const gatewayLine = document.createElement("span");
      gatewayLine.textContent = `Gateway: ${gateway}`;
      const counterpartLine = document.createElement("span");
      counterpartLine.textContent = `Counterpart: ${counterpart}`;
      output.append(gatewayLine, counterpartLine);
    } catch (error) {
      output.textContent = getErrorMessage(error);
    }
  });
}

function attachPublicHandlers(): void {
  formById("approve-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("approve-form");
    await runTransaction(form, "Approve", () => writeContract("approve", [
      parseAddress(getInput(form, "spender"), "Spender"),
      parseTokenAmount(getInput(form, "amount")),
    ]));
  });

  formById("transfer-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("transfer-form");
    await runTransaction(form, "Transfer", () => writeContract("transfer", [
      parseAddress(getInput(form, "to"), "Recipient"),
      parseTokenAmount(getInput(form, "amount")),
    ]));
  });

  formById("transfer-from-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("transfer-from-form");
    await runTransaction(form, "Transfer from", () => writeContract("transferFrom", [
      parseAddress(getInput(form, "from"), "Source"),
      parseAddress(getInput(form, "to"), "Recipient"),
      parseTokenAmount(getInput(form, "amount")),
    ]));
  });

  formById("deposit-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("deposit-form");
    await runTransaction(form, "Deposit", () => writeContract("deposit", [
      parseAddress(getInput(form, "token"), "Underlying token"),
      parseUint(getInput(form, "amount"), "Amount"),
      parseAddress(getInput(form, "target"), "Target"),
      parseAddress(getInput(form, "src"), "Source"),
    ]));
  });

  formById("withdraw-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("withdraw-form");
    const args = [
      parseAddress(getInput(form, "token"), "Underlying token"),
      parseUint(getInput(form, "amount"), "Amount"),
      parseAddress(getInput(form, "target"), "Target"),
    ] as const;
    await runTransaction(form, "Withdraw", () =>
      topology === "modular"
        ? writeCall(requireContractAddress(), modularCoreAbi, "withdraw", args)
        : writeContract("widthdraw", args),
    );
  });

  formById("withdraw-approve-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("withdraw-approve-form");
    const args = [
      parseAddress(getInput(form, "token"), "Underlying token"),
      parseUint(getInput(form, "amount"), "Amount"),
      parseAddress(getInput(form, "target"), "Target / spender"),
    ] as const;
    await runTransaction(form, "Withdraw + approve", () =>
      topology === "modular"
        ? writeCall(requireContractAddress(), modularCoreAbi, "withdrawApprove", args)
        : writeContract("widthdrawApprove", args),
    );
  });

  formById("crosschain-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("crosschain-form");
    let gas: { payment: GasPayment; gasEth: string } | undefined;
    try {
      const { sender } = assertWriteReady();
      const amount = parseTokenAmount(getInput(form, "amount"));
      const destChainId = parseChainId(getInput(form, "destChain"));
      const recipient = parseAddress(getInput(form, "to"), "Recipient");
      const to = formatEvmV1(destChainId, recipient);
      if (getCheckbox(form, "payGas")) {
        gas = { payment: await buildGasPayment(destChainId, sender, to, recipient, amount), gasEth: getOptionalInput(form, "gasAmount") };
      }
      const sent = await runTransaction(form, "Cross-chain transfer", () =>
        topology === "modular"
          ? writeBridge("crosschainTransfer", [requireContractAddress(), to, amount])
          : writeContract("crosschainTransfer", [to, amount]),
      );
      if (sent && gas) {
        await runTransaction(form, "Destination gas payment", () => submitGasPayment(gas!.payment, gas!.gasEth));
      }
    } catch (error) {
      const message = getErrorMessage(error);
      setStatus(message, "error");
      addActivity(`Cross-chain transfer failed: ${message}`, "error");
    }
  });

  formById("crosschain-from-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("crosschain-from-form");
    let gas: { payment: GasPayment; gasEth: string } | undefined;
    try {
      assertWriteReady();
      const from = parseAddress(getInput(form, "from"), "Source");
      const amount = parseTokenAmount(getInput(form, "amount"));
      const destChainId = parseChainId(getInput(form, "destChain"));
      const recipient = parseAddress(getInput(form, "to"), "Recipient");
      const to = formatEvmV1(destChainId, recipient);
      if (getCheckbox(form, "payGas")) {
        gas = { payment: await buildGasPayment(destChainId, from, to, recipient, amount), gasEth: getOptionalInput(form, "gasAmount") };
      }
      const sent = await runTransaction(form, "Cross-chain transfer from", () =>
        topology === "modular"
          ? writeBridge("crosschainTransferFrom", [requireContractAddress(), from, to, amount])
          : writeContract("crosschainTransferFrom", [from, to, amount]),
      );
      if (sent && gas) {
        await runTransaction(form, "Destination gas payment", () => submitGasPayment(gas!.payment, gas!.gasEth));
      }
    } catch (error) {
      const message = getErrorMessage(error);
      setStatus(message, "error");
      addActivity(`Cross-chain transfer failed: ${message}`, "error");
    }
  });

  ["crosschain-form", "crosschain-from-form"].forEach((id) => {
    const form = formById(id);
    const checkbox = form.elements.namedItem("payGas");
    if (checkbox instanceof HTMLInputElement) {
      checkbox.addEventListener("change", updateFormAvailability);
    }
  });

  formById("receive-message-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("receive-message-form");
    const args = [
      parseBytes32(getInput(form, "receiveId"), "Receive ID"),
      parseBytes(getInput(form, "sender"), "Sender bytes"),
      parseBytes(getInput(form, "payload"), "Payload bytes"),
    ] as const;
    await runTransaction(form, "Gateway message", () =>
      topology === "modular"
        ? writeBridge("receiveMessage", args)
        : writeContract("receiveMessage", args),
    );
  });
}

function attachOwnerHandlers(): void {
  formById("add-chain-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("add-chain-form");
    const gateway = parseAddress(getInput(form, "gateway"), "Gateway");
    const chain = parseUint(getInput(form, "chainId"), "Chain ID");
    await runTransaction(form, "Add chain", () =>
      topology === "modular" ? writeBridge("addChain", [gateway, chain]) : writeContract("addChain", [
      gateway,
      chain,
    ]));
  });

  formById("add-margin-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("add-margin-form");
    await runTransaction(form, "Add margin", () => writeContract("addMargin", [
      parseAddress(getInput(form, "token"), "Underlying token"),
      parseUint(getInput(form, "amount"), "Margin bits"),
    ]));
  });

  formById("sub-margin-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("sub-margin-form");
    await runTransaction(form, "Subtract margin", () => writeContract("subMargin", [
      parseAddress(getInput(form, "token"), "Underlying token"),
      parseUint(getInput(form, "amount"), "Margin bits"),
    ]));
  });

  formById("transfer-owner-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("transfer-owner-form");
    await runTransaction(form, "Transfer ownership", () => writeContract("transferOwnership", [
      parseAddress(getInput(form, "newOwner"), "New owner"),
    ]));
  });

  formById("renounce-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("renounce-form");
    await runTransaction(form, "Renounce ownership", () => writeContract("renounceOwnership", []));
  });

  formById("set-authority-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("set-authority-form");
    await runTransaction(form, "Set authority", () =>
      writeCall(requireContractAddress(), modularCoreAbi, "setAuthority", [
        parseAddress(getInput(form, "next"), "New authority module"),
        // OwnedAuthority-style modules expect abi.encode(owner); the connected account is
        // the sensible default. NullAuthority ignores the payload.
        encodeAbiParameters([{ type: "address" }], [account ?? zeroAddress]),
      ]),
    );
  });

  formById("finalize-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("finalize-form");
    await runTransaction(form, "Finalize module set", () =>
      writeCall(requireContractAddress(), modularCoreAbi, "finalizeModuleSet", []),
    );
  });
}

function providerErrorCode(error: unknown): number | undefined {
  if (typeof error !== "object" || error === null || !("code" in error)) return undefined;
  const code = (error as { code?: unknown }).code;
  return typeof code === "number" ? code : undefined;
}

async function switchToChain(targetChainId: number): Promise<void> {
  const targetChain = getSupportedChain(targetChainId);
  if (!targetChain) throw new Error("That network is not configured for this deployment.");
  selectedChainId = targetChainId;

  if (!provider || !account) {
    readClient = createReadClient(targetChainId);
    restoreSessionDeployment(targetChainId);
    renderConnection();
    renderDeployEstimate();
    await refreshCreateXAvailability();
    await refreshContractState();
    return;
  }

  try {
    await provider.request({
      method: "wallet_switchEthereumChain",
      params: [{ chainId: `0x${targetChainId.toString(16)}` }],
    });
  } catch (error) {
    if (providerErrorCode(error) !== 4902) throw error;
    const rpcUrl = getRpcUrl(targetChainId);
    if (!rpcUrl) throw new Error(`No RPC URL is configured for ${targetChain.name}.`);
    await provider.request({
      method: "wallet_addEthereumChain",
      params: [{
        chainId: `0x${targetChainId.toString(16)}`,
        chainName: targetChain.name,
        nativeCurrency: targetChain.nativeCurrency,
        rpcUrls: [rpcUrl],
        blockExplorerUrls: targetChain.blockExplorers?.default?.url
          ? [targetChain.blockExplorers.default.url]
          : undefined,
      }],
    });
    await provider.request({
      method: "wallet_switchEthereumChain",
      params: [{ chainId: `0x${targetChainId.toString(16)}` }],
    });
  }

  await syncWallet();
}

async function connectWallet(): Promise<void> {
  if (!provider) {
    setStatus("No browser wallet was found. Install MetaMask or another EIP-1193 wallet.", "warning");
    addActivity("Wallet connection unavailable", "warning");
    return;
  }
  try {
    const addresses = await provider.request({ method: "eth_requestAccounts" });
    if (!addresses[0]) throw new Error("The wallet did not return an account.");
    await syncWallet(addresses[0]);
    setStatus("Wallet connected.", "success");
    addActivity(`Connected ${shortenAddress(account ?? addresses[0])}`, "success");
  } catch (error) {
    const message = getErrorMessage(error);
    setStatus(message, "error");
    addActivity(`Wallet connection failed: ${message}`, "error");
  }
}

async function syncWallet(nextAccount?: Address): Promise<void> {
  if (!provider) return;
  refreshGeneration += 1;
  contractStateReady = false;
  ownerAddress = undefined;
  renderConnection();
  renderOwnerActions();
  const accounts = nextAccount ? [nextAccount] : await provider.request({ method: "eth_accounts" });
  account = accounts[0] ? getAddress(accounts[0]) : undefined;
  const rawChainId = await provider.request({ method: "eth_chainId" });
  chainId = Number.parseInt(rawChainId, 16);
  currentSafeAddresses = null; // Safe infrastructure is per-chain; re-resolve after a switch
  const activeChain = getSupportedChain(chainId);
  if (activeChain) selectedChainId = activeChain.id;
  walletClient = account ? createWalletClientForChain(chainId, provider) : undefined;
  readClient = activeChain
    ? createReadClient(activeChain.id, provider)
    : createReadClient(selectedChainId);
  restoreSessionDeployment(activeChain?.id ?? selectedChainId);
  const deployOwner = formById("deploy-form").elements.namedItem("owner");
  if (deployOwner instanceof HTMLInputElement && !deployOwner.value && account) deployOwner.value = account;
  renderConnection();
  await refreshCreateXAvailability();
  await refreshContractState();
}

function resetWallet(): void {
  refreshGeneration += 1;
  contractStateReady = false;
  account = undefined;
  chainId = undefined;
  currentSafeAddresses = null;
  walletClient = undefined;
  readClient = createReadClient(selectedChainId);
  ownerAddress = undefined;
  renderConnection();
  renderOwnerActions();
  setStatus("Wallet disconnected.", "info");
  addActivity("Wallet disconnected", "info");
}

function unwireProviderEvents(): void {
  if (!boundProvider || !boundProviderHandlers) return;
  boundProvider.removeListener("accountsChanged", boundProviderHandlers.accountsChanged);
  boundProvider.removeListener("chainChanged", boundProviderHandlers.chainChanged);
  boundProvider.removeListener("disconnect", boundProviderHandlers.disconnect);
  boundProvider = undefined;
  boundProviderHandlers = undefined;
}

function wireProviderEvents(): void {
  unwireProviderEvents();
  const currentProvider = provider;
  if (!currentProvider) return;

  const accountsChanged = (accounts: Address[]) => {
    if (provider !== currentProvider) return;
    if (accounts.length === 0) {
      resetWallet();
      return;
    }
    void syncWallet(accounts[0]).catch((error: unknown) => setStatus(getErrorMessage(error), "error"));
  };
  const chainChanged = () => {
    if (provider !== currentProvider) return;
    void syncWallet().catch((error: unknown) => setStatus(getErrorMessage(error), "error"));
  };
  const disconnect = () => {
    if (provider === currentProvider) resetWallet();
  };

  boundProvider = currentProvider;
  boundProviderHandlers = { accountsChanged, chainChanged, disconnect };
  currentProvider.on("accountsChanged", accountsChanged);
  currentProvider.on("chainChanged", chainChanged);
  currentProvider.on("disconnect", disconnect);
}

function initialize(): void {
  renderContractAddress();
  if (!activeContractAddress) {
    setNotice(configNotice, "No contract is configured yet. Connect a wallet and use Deploy Token to create one, or set VITE_TOKEN_ADDRESS and rebuild.", "warning");
    addActivity("Contract address is not configured; deploy mode is available", "warning");
  }

  copyAddressButton.addEventListener("click", async () => {
    if (!activeContractAddress) {
      setStatus("There is no token address to copy.", "warning");
      return;
    }
    try {
      await navigator.clipboard.writeText(activeContractAddress);
      setStatus("Contract address copied.", "success");
    } catch {
      setStatus("Clipboard access was denied by the browser.", "warning");
    }
  });

  connectButton.addEventListener("click", () => void connectWallet());
  walletSelect.addEventListener("change", () => {
    if (!walletSelect.value) return;
    void selectWallet(walletSelect.value).catch((error: unknown) => {
      setStatus(getErrorMessage(error), "error");
      addActivity(`Wallet selection failed: ${getErrorMessage(error)}`, "error");
    });
  });
  networkSelect.addEventListener("change", () => {
    const targetChainId = Number(networkSelect.value);
    if (!Number.isSafeInteger(targetChainId)) return;
    void switchToChain(targetChainId).catch((error: unknown) => {
      renderConnection();
      setStatus(getErrorMessage(error), "error");
      addActivity(`Network switch failed: ${getErrorMessage(error)}`, "error");
    });
  });
  byId<HTMLButtonElement>("clear-activity").addEventListener("click", () => {
    activityList.replaceChildren();
    const empty = document.createElement("li");
    empty.className = "empty-activity";
    empty.textContent = "No activity in this session.";
    activityList.append(empty);
  });

  readClient = createReadClient(selectedChainId);
  restoreSessionDeployment(selectedChainId);
  void loadDeployGasReport();
  if (window.ethereum) {
    registerWallet({ id: "injected", provider: window.ethereum, name: "Browser wallet" });
  }
  window.addEventListener("eip6963:announceProvider", handleAnnounceProvider);
  window.dispatchEvent(new Event("eip6963:requestProvider"));
  const chainOptions = byId<HTMLDataListElement>("chain-options");
  for (const chain of SUPPORTED_CHAINS) {
    const option = document.createElement("option");
    option.value = String(chain.id);
    option.label = chain.name;
    chainOptions.append(option);
  }

  attachReadHandlers();
  attachPublicHandlers();
  attachDeployHandlers();
  attachSafeOwnershipHandlers();
  wireProviderEvents();
  renderWalletOptions();
  renderConnection();
  void refreshCreateXAvailability();
  updateFormAvailability();

  if (!provider) {
    const walletMessage = "No injected wallet detected. Read-only calls use the selected network's public RPC; connect a wallet to send transactions.";
    const message = activeContractAddress
      ? walletMessage
      : `Deploy a token from the Deploy panel, or set VITE_TOKEN_ADDRESS in .env and rebuild. ${walletMessage}`;
    setNotice(configNotice, message, activeContractAddress ? "info" : "warning");
  }

  if (provider) {
    void syncWallet().catch(() => {
      // eth_accounts and eth_chainId can fail for a locked wallet; the user can still connect explicitly.
      renderConnection();
      updateFormAvailability();
    });
  } else {
    void refreshContractState();
  }
}

initialize();
