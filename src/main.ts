import {
  createPublicClient,
  createWalletClient,
  custom,
  encodeAbiParameters,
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
import { axelarAdapterAbi, axelarGasServiceAbi, createXAbi, tokenAbi } from "./abi";
import { formatEvmV1 } from "./interop";
import {
  buildInitCode,
  CREATEX_ADDRESS,
  DEFAULT_TOKEN_NAME,
  DEFAULT_TOKEN_SYMBOL,
  DEPLOY_SALT,
  predictCreateXAddress,
} from "./deploy";
import {
  TOKEN_COMPILER_VERSION,
  TOKEN_CONTRACT_IDENTIFIER,
  TOKEN_CREATION_BYTECODE,
} from "./generated/token-bytecode";
import {
  CONTRACT_ADDRESS,
  DEFAULT_CHAIN_ID,
  GAS_SERVICE_ADDRESS,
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

app.innerHTML = `
  <div class="page-shell">
    <header class="site-header">
      <a class="brand" href="/" aria-label="Token dashboard home">
        <span class="brand-mark">G</span>
        <span>
          <span class="brand-name" id="brand-name">Token dashboard</span>
          <span class="brand-subtitle">Cross-chain ERC-20 control room</span>
        </span>
      </a>
      <div class="header-actions">
        <label class="wallet-control" for="wallet-select">
          <span>Wallet</span>
          <select id="wallet-select" aria-label="Select wallet"></select>
        </label>
        <label class="network-control" for="network-select">
          <span>Network</span>
          <select id="network-select" aria-label="Select deployed network"></select>
        </label>
        <span class="network-pill" id="network-pill">Wallet not connected</span>
        <button class="button button-primary" id="connect-button" type="button">Connect wallet</button>
      </div>
    </header>

    <main>
      <section class="hero">
        <div>
          <p class="eyebrow">On-chain token operations</p>
          <h1>One clear view of your token.</h1>
          <p class="hero-copy">Read the deployed contract, manage balances, and send transactions from the wallet you choose.</p>
        </div>
        <div class="contract-chip">
          <span class="status-dot" aria-hidden="true"></span>
          <span>
            <span class="chip-label">Deterministic contract</span>
            <code id="contract-address">Not configured</code>
          </span>
          <button class="icon-button" id="copy-address" type="button" aria-label="Copy contract address" title="Copy contract address">⧉</button>
        </div>
      </section>

      <div class="notice hidden" id="config-notice" role="status"></div>
      <div class="notice hidden" id="chain-notice" role="status"></div>
      <div class="notice hidden" id="status-notice" role="status" aria-live="polite"></div>

      <section class="stats-grid" aria-label="Token summary">
        <article class="stat-card stat-card-accent">
          <span class="stat-label">Token</span>
          <strong class="stat-value" id="token-name">—</strong>
          <span class="stat-detail" id="token-symbol">Connect a wallet to read the contract</span>
        </article>
        <article class="stat-card">
          <span class="stat-label">Total supply</span>
          <strong class="stat-value" id="total-supply">—</strong>
          <span class="stat-detail" id="token-decimals">Decimals: —</span>
        </article>
        <article class="stat-card">
          <span class="stat-label">Your balance</span>
          <strong class="stat-value" id="account-balance">—</strong>
          <span class="stat-detail" id="account-address">No wallet connected</span>
        </article>
        <article class="stat-card">
          <span class="stat-label">Contract owner</span>
          <strong class="stat-value mono" id="owner-address">—</strong>
          <span class="stat-detail" id="owner-status">Ownership is checked on-chain</span>
        </article>
      </section>

      <section class="panel" aria-labelledby="read-heading">
        <div class="section-heading">
          <div>
            <p class="eyebrow">Read-only calls</p>
            <h2 id="read-heading">Inspect the contract</h2>
          </div>
          <span class="section-kicker">No gas required</span>
        </div>
        <div class="form-grid form-grid-three">
          <form class="action-card" id="balance-form" data-read-form>
            <div class="card-heading"><h3>Balance</h3><span class="function-name">balanceOf</span></div>
            <label>Account <input name="account" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <button class="button button-secondary" type="submit">Read balance</button>
            <output class="form-result" id="balance-result" aria-live="polite">—</output>
          </form>
          <form class="action-card" id="allowance-form" data-read-form>
            <div class="card-heading"><h3>Allowance</h3><span class="function-name">allowance</span></div>
            <label>Token owner <input name="owner" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Spender <input name="spender" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <button class="button button-secondary" type="submit">Read allowance</button>
            <output class="form-result" id="allowance-result" aria-live="polite">—</output>
          </form>
          <form class="action-card" id="link-form" data-read-form>
            <div class="card-heading"><h3>Cross-chain link</h3><span class="function-name">getLink</span></div>
            <label>Chain identifier <input name="chain" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <button class="button button-secondary" type="submit">Read link</button>
            <output class="form-result result-stack" id="link-result" aria-live="polite">—</output>
          </form>
        </div>
      </section>

      <section class="panel" aria-labelledby="public-heading">
        <div class="section-heading">
          <div>
            <p class="eyebrow">Wallet transactions</p>
            <h2 id="public-heading">Public token actions</h2>
          </div>
          <span class="section-kicker">Requires a connected wallet</span>
        </div>
        <div class="form-grid form-grid-three">
          <form class="action-card" id="approve-form" data-write-form>
            <div class="card-heading"><h3>Approve spender</h3><span class="function-name">approve</span></div>
            <label>Spender <input name="spender" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Amount <input name="amount" type="text" inputmode="decimal" placeholder="0.0" required /></label>
            <button class="button button-primary" type="submit">Approve</button>
          </form>
          <form class="action-card" id="transfer-form" data-write-form>
            <div class="card-heading"><h3>Transfer tokens</h3><span class="function-name">transfer</span></div>
            <label>Recipient <input name="to" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Amount <input name="amount" type="text" inputmode="decimal" placeholder="0.0" required /></label>
            <button class="button button-primary" type="submit">Transfer</button>
          </form>
          <form class="action-card" id="transfer-from-form" data-write-form>
            <div class="card-heading"><h3>Transfer from</h3><span class="function-name">transferFrom</span></div>
            <label>From <input name="from" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>To <input name="to" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Amount <input name="amount" type="text" inputmode="decimal" placeholder="0.0" required /></label>
            <button class="button button-primary" type="submit">Transfer from</button>
          </form>
          <form class="action-card" id="deposit-form" data-write-form>
            <div class="card-heading"><h3>Deposit underlying</h3><span class="function-name">deposit</span></div>
            <p class="field-help">Amount uses the underlying token's base units. Approve this contract first.</p>
            <label>Underlying token <input name="token" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Amount <input name="amount" type="text" inputmode="numeric" placeholder="0" required /></label>
            <label>Target <input name="target" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Source <input name="src" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <button class="button button-primary" type="submit">Deposit</button>
          </form>
          <form class="action-card" id="withdraw-form" data-write-form>
            <div class="card-heading"><h3>Withdraw underlying</h3><span class="function-name">widthdraw</span></div>
            <p class="field-help">The contract spells this function <code>widthdraw</code>; amount is in token base units.</p>
            <label>Underlying token <input name="token" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Amount <input name="amount" type="text" inputmode="numeric" placeholder="0" required /></label>
            <label>Target <input name="target" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <button class="button button-primary" type="submit">Withdraw</button>
          </form>
          <form class="action-card" id="withdraw-approve-form" data-write-form>
            <div class="card-heading"><h3>Withdraw + approve</h3><span class="function-name">widthdrawApprove</span></div>
            <p class="field-help">Burns this token and increases the target's allowance on the underlying token.</p>
            <label>Underlying token <input name="token" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Amount <input name="amount" type="text" inputmode="numeric" placeholder="0" required /></label>
            <label>Target / spender <input name="target" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <button class="button button-primary" type="submit">Withdraw + approve</button>
          </form>
          <form class="action-card" id="crosschain-form" data-write-form>
            <div class="card-heading"><h3>Cross-chain transfer</h3><span class="function-name">crosschainTransfer</span></div>
            <p class="field-help">Bridges via the chain's ERC-7786 gateway. Destination execution needs prepaid Axelar gas.</p>
            <label>Destination chain ID <input name="destChain" type="text" inputmode="numeric" list="chain-options" placeholder="10" autocomplete="off" required /></label>
            <label>Recipient <input name="to" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Amount <input name="amount" type="text" inputmode="decimal" placeholder="0.0" required /></label>
            <label class="checkbox-label"><input name="payGas" type="checkbox" checked /> Prepay destination gas (Axelar)</label>
            <label class="gas-amount">Gas amount (native) <input name="gasAmount" type="text" inputmode="decimal" placeholder="0.0005" autocomplete="off" /></label>
            <button class="button button-primary" type="submit">Send cross-chain</button>
          </form>
          <form class="action-card" id="crosschain-from-form" data-write-form>
            <div class="card-heading"><h3>Cross-chain from</h3><span class="function-name">crosschainTransferFrom</span></div>
            <p class="field-help">Requires allowance from the source account.</p>
            <label>From <input name="from" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Destination chain ID <input name="destChain" type="text" inputmode="numeric" list="chain-options" placeholder="10" autocomplete="off" required /></label>
            <label>Recipient <input name="to" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Amount <input name="amount" type="text" inputmode="decimal" placeholder="0.0" required /></label>
            <label class="checkbox-label"><input name="payGas" type="checkbox" checked /> Prepay destination gas (Axelar)</label>
            <label class="gas-amount">Gas amount (native) <input name="gasAmount" type="text" inputmode="decimal" placeholder="0.0005" autocomplete="off" /></label>
            <button class="button button-primary" type="submit">Send from</button>
          </form>
          <form class="action-card" id="receive-message-form" data-write-form>
            <div class="card-heading"><h3>Gateway message</h3><span class="function-name">receiveMessage</span></div>
            <p class="field-help">ERC-7786 gateway callback. Direct wallet calls normally revert unless the wallet is an authorized gateway.</p>
            <label>Receive ID <input name="receiveId" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Sender bytes <input name="sender" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Payload bytes <input name="payload" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <button class="button button-primary" type="submit">Call gateway entrypoint</button>
          </form>
        </div>
      </section>

      <section class="panel" aria-labelledby="deploy-heading">
        <div class="section-heading">
          <div>
            <p class="eyebrow">Deploy</p>
            <h2 id="deploy-heading">Deploy the token from your wallet</h2>
          </div>
          <span class="section-kicker" id="deploy-mode">Checking CreateX…</span>
        </div>
        <div class="form-grid form-grid-three">
          <form class="action-card" id="deploy-form" data-deploy-form>
            <div class="card-heading"><h3>Deploy Token</h3><span class="function-name">CreateX · CREATE2</span></div>
            <p class="field-help" id="deploy-explainer">With the Forge defaults, this uses the same salt and bytecode as script/Deploy.s.sol; the predicted address updates with your constructor inputs.</p>
            <label>Owner <input name="owner" type="text" placeholder="0x…" autocomplete="off" required /></label>
            <label>Name <input name="name" type="text" value="GoatCoin" required /></label>
            <label>Symbol <input name="symbol" type="text" value="GOAT" required /></label>
            <output class="form-result" id="deploy-predicted" aria-live="polite">—</output>
            <button class="button button-primary" type="submit">Deploy</button>
          </form>
          <div class="action-card">
            <div class="card-heading"><h3>Result</h3><span class="function-name">deployment</span></div>
            <output class="form-result result-stack" id="deploy-result" aria-live="polite">No deployment in this session.</output>
            <div class="result-actions">
              <button class="button button-secondary" id="use-deployment-button" type="button" disabled>Use this deployment</button>
              <button class="button button-secondary" id="verify-button" type="button" disabled>Verify on Sourcify</button>
            </div>
            <output class="form-result" id="verify-result" aria-live="polite"></output>
          </div>
        </div>
      </section>

      <section class="panel owner-panel hidden" id="owner-panel" aria-labelledby="owner-heading"></section>

      <section class="activity-panel" aria-labelledby="activity-heading">
        <div class="section-heading compact-heading">
          <div>
            <p class="eyebrow">Session log</p>
            <h2 id="activity-heading">Recent activity</h2>
          </div>
          <button class="text-button" id="clear-activity" type="button">Clear</button>
        </div>
        <ol class="activity-list" id="activity-list">
          <li class="empty-activity">Connect a wallet to begin.</li>
        </ol>
      </section>
    </main>

    <datalist id="chain-options"></datalist>

    <footer class="site-footer">
      <span>Vite · TypeScript · Vanilla HTML</span>
      <span>Same address on every configured deployment network.</span>
    </footer>
  </div>
`;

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

const SESSION_DEPLOYMENT_PREFIX = "goatcoin.session-deployment.";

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

  const [gateway] = await client.readContract({
    address: requireContractAddress(),
    abi: tokenAbi,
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

  // Mirrors BridgeFungible._crosschainTransfer: abi.encode(senderIA, addrBytes20, amount)
  const tokenPayload = encodeAbiParameters(
    [{ type: "bytes" }, { type: "bytes" }, { type: "uint256" }],
    [formatEvmV1(chainId, from), recipient, amount],
  );
  // Mirrors AxelarGatewayAdapter.sendMessage: abi.encode(senderIA, recipientIA, tokenPayload)
  const payload = encodeAbiParameters(
    [{ type: "bytes" }, { type: "bytes" }, { type: "bytes" }],
    [formatEvmV1(chainId, requireContractAddress()), to, tokenPayload],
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

async function writeContract(
  functionName: string,
  args: readonly unknown[],
): Promise<Hash> {
  const { client, sender } = assertWriteReady();
  return client.writeContract({
    address: requireContractAddress(),
    abi: tokenAbi,
    functionName: functionName as never,
    args: args as never,
    account: sender,
    chain: getSupportedChain(chainId),
  });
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
    const initCode = buildInitCode(TOKEN_CREATION_BYTECODE, getAddress(ownerValue), name, symbol);
    output.textContent = `Predicted address: ${predictCreateXAddress(initCode)}`;
  } catch (error) {
    output.textContent = getErrorMessage(error);
  }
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
  updateDeployControls();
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

async function deployFromWallet(form: HTMLFormElement): Promise<void> {
  const targetChain = getSupportedChain(chainId);
  if (!walletClient || !account || !targetChain) {
    throw new Error("Connect a wallet on a supported network before deploying.");
  }
  const owner = parseAddress(getInput(form, "owner"), "Owner");
  const name = getInput(form, "name");
  const symbol = getInput(form, "symbol");
  const initCode = buildInitCode(TOKEN_CREATION_BYTECODE, owner, name, symbol);
  let hash: Hash;
  let predicted: Address | undefined;

  if (createXAvailable === undefined) {
    throw new Error("CreateX availability has not been confirmed by the selected network.");
  }
  if (createXAvailable) {
    predicted = predictCreateXAddress(initCode);
    const existingCode = await readClient?.getCode({ address: predicted });
    if (existingCode && existingCode !== "0x") throw new Error(`A token is already deployed at ${predicted}.`);
    hash = await walletClient.writeContract({
      address: CREATEX_ADDRESS,
      abi: createXAbi,
      functionName: "deployCreate2",
      args: [DEPLOY_SALT, initCode],
      account,
      chain: targetChain,
    });
  } else {
    hash = await walletClient.sendTransaction({ account, data: initCode, chain: targetChain });
  }

  setStatus(`Token deployment submitted: ${shortenAddress(hash, 10)}`, "info");
  addActivity(`Token deployment submitted (${shortenAddress(hash, 10)})`, "info");
  const client = readClient;
  if (!client) throw new Error("The selected network has no readable RPC client.");
  const receipt = await client.waitForTransactionReceipt({ hash });
  if (receipt.status === "reverted") throw new Error("The token deployment was reverted.");
  const address = predicted ?? receipt.contractAddress;
  if (!address) throw new Error("The deployment receipt did not include a contract address.");
  const deployedCode = await client.getCode({ address });
  if (!deployedCode || deployedCode === "0x") throw new Error("The receipt succeeded but no contract code was found.");

  lastDeployment = { address, hash, chainId: chainId ?? targetChain.id, viaCreateX: Boolean(predicted) };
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
  for (const name of ["owner", "name", "symbol"]) {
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
  const isOwner = Boolean(account && getSupportedChain(chainId) && ownerAddress && sameAddress(account, ownerAddress));
  if (!isOwner) {
    ownerPanel.replaceChildren();
    ownerPanel.classList.add("hidden");
    ownerPanelIsRendered = false;
    setText("owner-status", ownerAddress ? "Connected wallet is not the owner" : "Ownership is checked on-chain");
    return;
  }

  if (!ownerPanelIsRendered) {
    ownerPanel.innerHTML = `
      <div class="section-heading">
        <div>
          <p class="eyebrow eyebrow-owner">Owner access</p>
          <h2 id="owner-heading">Contract administration</h2>
        </div>
        <span class="owner-badge">Owner wallet verified</span>
      </div>
      <p class="owner-intro">These controls are only rendered after the connected account matches <code>owner()</code> on-chain.</p>
      <div class="form-grid form-grid-three">
        <form class="action-card owner-card" id="add-chain-form" data-write-form>
          <div class="card-heading"><h3>Register chain</h3><span class="function-name">addChain</span></div>
          <label>Gateway <input name="gateway" type="text" placeholder="0x…" autocomplete="off" required /></label>
          <label>Chain ID <input name="chainId" type="text" inputmode="numeric" placeholder="1" required /></label>
          <button class="button button-owner" type="submit">Add chain</button>
        </form>
        <form class="action-card owner-card" id="add-margin-form" data-write-form>
          <div class="card-heading"><h3>Add margin</h3><span class="function-name">addMargin</span></div>
          <label>Underlying token <input name="token" type="text" placeholder="0x…" autocomplete="off" required /></label>
          <label>Margin bits <input name="amount" type="text" inputmode="numeric" placeholder="3" required /></label>
          <button class="button button-owner" type="submit">Add margin</button>
        </form>
        <form class="action-card owner-card" id="sub-margin-form" data-write-form>
          <div class="card-heading"><h3>Subtract margin</h3><span class="function-name">subMargin</span></div>
          <label>Underlying token <input name="token" type="text" placeholder="0x…" autocomplete="off" required /></label>
          <label>Margin bits <input name="amount" type="text" inputmode="numeric" placeholder="1" required /></label>
          <button class="button button-owner" type="submit">Subtract margin</button>
        </form>
        <form class="action-card owner-card" id="transfer-owner-form" data-write-form>
          <div class="card-heading"><h3>Transfer ownership</h3><span class="function-name">transferOwnership</span></div>
          <label>New owner <input name="newOwner" type="text" placeholder="0x…" autocomplete="off" required /></label>
          <p class="field-help">The current wallet will lose access after confirmation.</p>
          <button class="button button-owner" type="submit">Transfer ownership</button>
        </form>
        <form class="action-card owner-card danger-card" id="renounce-form" data-write-form>
          <div class="card-heading"><h3>Renounce ownership</h3><span class="function-name">renounceOwnership</span></div>
          <p class="field-help">This permanently removes the owner and disables all owner-gated functions.</p>
          <label class="checkbox-label"><input name="confirm" type="checkbox" required /> I understand this cannot be undone.</label>
          <button class="button button-danger" type="submit">Renounce ownership</button>
        </form>
      </div>
    `;
    attachOwnerHandlers();
    ownerPanelIsRendered = true;
  }
  ownerPanel.classList.remove("hidden");
  setText("owner-status", "Connected wallet is the owner");
}

async function refreshContractState(): Promise<void> {
  const generation = ++refreshGeneration;
  contractStateReady = false;
  // Never retain owner privileges while an account/network change is being read.
  // The admin DOM is recreated only after owner() has succeeded for this state.
  ownerAddress = undefined;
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
  const balance = valueAt<bigint>(5);

  if (name) tokenName = name;
  if (symbol) tokenSymbol = symbol;
  if (decimals !== undefined) {
    tokenDecimals = Number(decimals);
    contractStateReady = true;
  }
  ownerAddress = chainOwner;

  setText("brand-name", tokenName);
  setText("token-name", tokenName);
  setText("token-symbol", tokenSymbol);
  setText("token-decimals", `Decimals: ${tokenDecimals}`);
  setText("total-supply", totalSupply === undefined ? "—" : formatTokenAmount(totalSupply));
  if (balance !== undefined) setText("account-balance", `${formatTokenAmount(balance)} ${tokenSymbol}`);
  if (chainOwner) {
    setText("owner-address", shortenAddress(chainOwner));
    setTitle("owner-address", chainOwner);
  } else {
    setText("owner-address", "Unavailable");
    setTitle("owner-address", "");
  }
  renderOwnerActions();
  updateFormAvailability();

  const readFailed = results.slice(0, 5).every((result) => result.status === "rejected");
  if (readFailed) {
    setStatus("Unable to read this contract on the current network.", "warning");
  } else {
    setNotice(configNotice, undefined);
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
    await runTransaction(form, "Withdraw", () => writeContract("widthdraw", [
      parseAddress(getInput(form, "token"), "Underlying token"),
      parseUint(getInput(form, "amount"), "Amount"),
      parseAddress(getInput(form, "target"), "Target"),
    ]));
  });

  formById("withdraw-approve-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("withdraw-approve-form");
    await runTransaction(form, "Withdraw + approve", () => writeContract("widthdrawApprove", [
      parseAddress(getInput(form, "token"), "Underlying token"),
      parseUint(getInput(form, "amount"), "Amount"),
      parseAddress(getInput(form, "target"), "Target / spender"),
    ]));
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
      const sent = await runTransaction(form, "Cross-chain transfer", () => writeContract("crosschainTransfer", [to, amount]));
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
      const sent = await runTransaction(form, "Cross-chain transfer from", () => writeContract("crosschainTransferFrom", [from, to, amount]));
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
    await runTransaction(form, "Gateway message", () => writeContract("receiveMessage", [
      parseBytes32(getInput(form, "receiveId"), "Receive ID"),
      parseBytes(getInput(form, "sender"), "Sender bytes"),
      parseBytes(getInput(form, "payload"), "Payload bytes"),
    ]));
  });
}

function attachOwnerHandlers(): void {
  formById("add-chain-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = formById("add-chain-form");
    await runTransaction(form, "Add chain", () => writeContract("addChain", [
      parseAddress(getInput(form, "gateway"), "Gateway"),
      parseUint(getInput(form, "chainId"), "Chain ID"),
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
