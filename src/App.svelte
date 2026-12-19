<script lang="ts">
  /**
   * Token dashboard (master plan §6.6 T-7.2): the m3-svelte port of the vanilla
   * dashboard. Every element id and form-field name from the vanilla page is
   * preserved so the 13 Playwright e2e tests drive the same surface. Business
   * logic modules (./deploy, ./privacy, ./safe-owner, ./private-batch,
   * ./interop, ./abi, ./config, ./generated/*) are untouched; the imperative
   * DOM wiring this component replaces lived in src/main.ts (git history).
   */
  import { onMount } from "svelte";
  import {
    AbiCoder,
    BrowserProvider,
    concat,
    Contract,
    formatUnits,
    getAddress,
    Interface,
    isAddress,
    JsonRpcProvider,
    parseEther,
    parseUnits,
    ZeroAddress,
    type Signer,
  } from "ethers";
  import type { Address, Hex } from "@mythdao/contract-api";
  import type { EIP1193Provider } from "@mythdao/contract-api/host-railgun";
  type Hash = Hex;
  /** Read side: an ethers Provider satisfies this (call/getCode/getLogs/…). */
  interface PublicClient {
    call(tx: { to: string; data: string }): Promise<string>;
    getCode(address: string): Promise<string>;
    getLogs(filter: { address?: string | string[]; topics?: (string | null)[]; fromBlock?: number | bigint; toBlock?: number | bigint }): Promise<unknown[]>;
    estimateGas(tx: { from?: string; to: string; data: string }): Promise<bigint>;
    waitForTransaction(hash: string): Promise<{ status: number | null; transactionHash: string; blockNumber: number } | null>;
    getBalance(address: string): Promise<bigint>;
    getFeeData(): Promise<{ gasPrice: bigint | null; maxFeePerGas: bigint | null; maxPriorityFeePerGas: bigint | null }>;
  }
  type WalletClient = Signer;
  const zeroAddress = ZeroAddress as Address;
  const coder = AbiCoder.defaultAbiCoder();
  const encodeAbiParameters = (types: readonly { type: string }[], values: readonly unknown[]): Hex =>
    coder.encode(types.map((t) => ParamType.from(t)), values as never) as Hex;
  const encodeFunctionData = (opts: { abi: unknown; functionName: string; args?: readonly unknown[] }): Hex => {
    const iface = new Interface(opts.abi as never);
    const frags = iface.fragments.filter(
      (f): f is import("ethers").FunctionFragment => f.type === "function" && (f as import("ethers").FunctionFragment).name === opts.functionName,
    );
    const frag = frags.length === 1 ? frags[0] : frags.find((f) => f.inputs.length === (opts.args ?? []).length);
    if (!frag) throw new Error(`no overload of ${opts.functionName} takes ${(opts.args ?? []).length} args`);
    return iface.encodeFunctionData(frag, opts.args ?? []) as Hex;
  };
  /** viem-style readContract on an ethers provider (single output unwrapped). */
  async function readContractCall(
    client: PublicClient,
    opts: { address: Address; abi: unknown; functionName: string; args?: readonly unknown[] },
  ): Promise<any> {
    const iface = new Interface(opts.abi as never);
    const raw = await client.call({
      to: opts.address,
      data: iface.encodeFunctionData(opts.functionName, opts.args ?? []),
    });
    const out = iface.decodeFunctionResult(opts.functionName, raw);
    return out.length === 1 ? out[0] : out;
  }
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
  import { createDirectContext } from "@mythdao/contract-api";
  import { Wallet } from "ethers";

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
  import { Button } from "m3-svelte";
  import "./style.css";
  import "m3-svelte-styles";
  import "m3-svelte-recommended-styles";

  type ReadClient = PublicClient;
  type WriteClient = WalletClient;
  type NoticeKind = "info" | "success" | "warning" | "error";

  interface WalletRegistration {
    id: string;
    provider: EIP1193Provider;
    name: string;
    rdns?: string;
  }

  interface Eip6963ProviderDetail {
    info?: { uuid?: string; name?: string; rdns?: string };
    provider?: EIP1193Provider;
  }

  interface Notice {
    message: string;
    kind: NoticeKind;
  }

  interface ActivityEntry {
    message: string;
    kind: NoticeKind;
    time: string;
  }

  interface DeploymentResult {
    address: Address;
    hash: Hash;
    chainId: number;
    viaCreateX: boolean;
  }

  type Topology = "legacy" | "modular";

  // ── state ────────────────────────────────────────────────────────────────────
  // The initial injected provider is captured once (vanilla semantics) — later
  // providers arrive through the EIP-6963 announce flow, not through this read.
  const initialProvider = typeof window !== "undefined" ? window.ethereum : undefined;
  let provider: EIP1193Provider | undefined = $state(initialProvider);
  let activeWalletId: string | undefined = $state(initialProvider ? "injected" : undefined);
  let walletRegistrations = $state<WalletRegistration[]>([]);
  let selectedChainId: number = $state(DEFAULT_CHAIN_ID);
  let readClient: ReadClient | undefined = $state();
  let walletClient: WriteClient | undefined = $state();
  let account: Address | undefined = $state();
  let chainId: number | undefined = $state();
  let tokenName = $state("Token");
  let tokenSymbol = $state("TOKEN");
  let tokenDecimals = $state(18);
  let contractStateReady = $state(false);
  let ownerAddress: Address | undefined = $state();
  let topology: Topology | undefined = $state();
  let authorityAddress: Address | undefined = $state();
  let authorityOwner: Address | undefined = $state();
  let moduleSetFinalized = $state(false);
  let bridgeAddress: Address | undefined = $state();
  let authorityAuthorized = $state(false);
  let authorityIsNull = $state(false);
  let activeContractAddress: Address | undefined = $state(CONTRACT_ADDRESS);
  let createXAvailable: boolean | undefined = $state();
  let lastDeployment: DeploymentResult | undefined = $state();
  let chipLabel = $state("Deterministic contract");

  // Notices & activity (the vanilla setNotice/addActivity DOM writes).
  let configNotice = $state<Notice>({ message: "", kind: "info" });
  let chainNotice = $state<Notice>({ message: "", kind: "info" });
  let statusNotice = $state<Notice>({ message: "", kind: "info" });
  let activity = $state<ActivityEntry[]>([]);
  let activityEmpty = $state("Connect a wallet to begin.");

  // Connection & summary display texts (the vanilla renderConnection/renderContractAddress).
  let connectLabel = $state("Connect wallet");
  let connectTitle = $state("Connect a browser wallet");
  let networkPill = $state("Wallet not connected");
  let networkPillWrong = $state(false);
  let contractAddressText = $state("Not configured");
  let accountAddressText = $state("No wallet connected");
  let accountAddressTitle = $state("");
  let accountBalanceText = $state("—");
  let totalSupplyText = $state("—");
  let tokenDecimalsText = $state("Decimals: —");
  let tokenSymbolDetail = $state("Connect a wallet to read the contract");
  let ownerAddressText = $state("—");
  let ownerAddressTitle = $state("");

  // Read-only form results.
  let balanceResult = $state("—");
  let allowanceResult = $state("—");
  let linkResult = $state<{ gateway: string; counterpart: string } | null>(null);
  let linkError = $state("");

  // Owner summary & admin panel.
  let ownerLabel = $state("Contract owner");
  let ownerStatus = $state("Ownership is checked on-chain");
  let ownerPanelVisible = $state(false);
  let legacyOnlyHidden = $state(false);
  let modularOnlyHidden = $state(true);

  // Deploy panel.
  let deployMode = $state("Checking CreateX…");
  let deployExplainer = $state(
    "With the Forge defaults, this uses the same salt and bytecode as script/Deploy.s.sol; the predicted address updates with your constructor inputs.",
  );
  let deployPredicted = $state("—");
  let deployOwnerStatus = $state("");
  let deployOwnerTone = $state<"info" | "error">("info");
  let safePredicted = $state("");
  let deployEstimate = $state("");
  let deployResult = $state<{ address: Address; hash: Hash; viaCreateX: boolean } | null>(null);
  let verifyResult = $state("");
  let useDeploymentDisabled = $state(true);
  let verifyDisabled = $state(true);
  let privacyHelpHidden = $state(true);
  let privacyHelpText = $state("");

  // Form models (the vanilla code read these via FormData).
  let balanceForm = $state({ account: "" });
  let allowanceForm = $state({ owner: "", spender: "" });
  let linkForm = $state({ chain: "" });
  let approveForm = $state({ spender: "", amount: "" });
  let transferForm = $state({ to: "", amount: "" });
  let transferFromForm = $state({ from: "", to: "", amount: "" });
  let depositForm = $state({ token: "", amount: "", target: "", src: "" });
  let withdrawForm = $state({ token: "", amount: "", target: "" });
  let withdrawApproveForm = $state({ token: "", amount: "", target: "" });
  let crosschainForm = $state({ destChain: "", to: "", amount: "", payGas: true, gasAmount: "" });
  let crosschainFromForm = $state({ from: "", destChain: "", to: "", amount: "", payGas: true, gasAmount: "" });
  let receiveMessageForm = $state({ receiveId: "", sender: "", payload: "" });
  let deployForm = $state({
    topology: "legacy" as Topology,
    owner: "",
    safeOwners: "",
    safeThreshold: 1,
    safeSaltNonce: 0,
    salt: "token",
    name: "Token",
    symbol: "TKN",
    perchain: false,
    executionMode: "direct" as "direct" | "railgun" | "railgun-full",
  });
  let addChainForm = $state({ gateway: "", chainId: "" });
  let addMarginForm = $state({ token: "", amount: "" });
  let subMarginForm = $state({ token: "", amount: "" });
  let transferOwnerForm = $state({ newOwner: "" });
  let renounceForm = $state({ confirm: false });
  let setAuthorityForm = $state({ next: "" });
  let finalizeForm = $state({ confirm: false });

  let busyForm = $state<string | null>(null);

  // Non-reactive internals (ports of the vanilla module lets).
  let refreshGeneration = 0;
  let ownerClassifyToken = 0;
  let ownerIdentityToken = 0;
  let safePreviewToken = 0;
  let currentSafeAddresses: SafeDeploymentAddresses | null = null;
  let deployGasReport: DeployGasReport | undefined;
  let boundProvider: EIP1193Provider | undefined;
  let boundProviderHandlers: {
    accountsChanged: (accounts: Address[]) => void;
    chainChanged: (chainId: string) => void;
    disconnect: () => void;
  } | undefined;

  const walletOptions = $derived(
    walletRegistrations.map((wallet) => ({
      id: wallet.id,
      label: wallet.rdns ? `${wallet.name} · ${wallet.rdns}` : wallet.name,
    })),
  );
  const canWrite = $derived(
    Boolean(activeContractAddress && walletClient && account && contractStateReady && getSupportedChain(chainId)),
  );
  const canRead = $derived(Boolean(activeContractAddress && readClient));
  const deployReady = $derived(
    Boolean(TOKEN_CREATION_BYTECODE && walletClient && account && getSupportedChain(chainId) && createXAvailable !== undefined),
  );
  const privacySupported = $derived(isPrivacySupported(chainId));
  const connectedChain = $derived(getSupportedChain(chainId));
  const selectedChain = $derived(getSupportedChain(selectedChainId));
  const isLegacyAdmin = $derived(
    Boolean(topology !== "modular" && account && getSupportedChain(chainId) && ownerAddress && sameAddress(account, ownerAddress)),
  );
  const isModularAdmin = $derived(
    Boolean(topology === "modular" && account && getSupportedChain(chainId) && authorityAuthorized),
  );
  const isAdmin = $derived(isLegacyAdmin || isModularAdmin);

  // ── helpers (ported from main.ts) ────────────────────────────────────────────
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

  function parseAddress(value: string, label: string): Address {
    if (!isAddress(value)) throw new Error(`${label} must be a valid address.`);
    return getAddress(value) as Address;
  }

  function parseChainId(value: string): number {
    if (!/^\d+$/.test(value)) throw new Error("Destination chain must be a positive chain id.");
    const id = Number(value);
    if (!Number.isSafeInteger(id) || id <= 0) throw new Error("Destination chain must be a positive chain id.");
    if (chainId !== undefined && id === chainId) throw new Error("Destination must be a different chain.");
    return id;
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

  function requireContractAddress(): Address {
    if (!activeContractAddress) throw new Error("Deploy a token or configure VITE_TOKEN_ADDRESS and rebuild the UI first.");
    return activeContractAddress;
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

  function createReadClient(targetChainId: number, transportProvider?: EIP1193Provider): ReadClient | undefined {
    const chain = getSupportedChain(targetChainId);
    if (!chain) return undefined;
    if (transportProvider) return new BrowserProvider(transportProvider, chain?.id) as never as PublicClient;
    const rpcUrl = getRpcUrl(targetChainId);
    return rpcUrl ? (new JsonRpcProvider(rpcUrl, chain?.id) as never as PublicClient) : undefined;
  }

  async function createWalletClientForChain(
    targetChainId: number,
    transportProvider: EIP1193Provider,
  ): Promise<WriteClient | undefined> {
    const chain = getSupportedChain(targetChainId);
    return transportProvider
      ? ((await new BrowserProvider(transportProvider, chain?.id).getSigner()) as never as WriteClient)
      : undefined;
  }

  function setNotice(notice: Notice, message: string | undefined, kind: NoticeKind = "info"): void {
    notice.message = message ?? "";
    notice.kind = kind;
  }

  function setStatus(message: string, kind: NoticeKind = "info"): void {
    statusNotice = { message, kind };
  }

  function addActivity(message: string, kind: NoticeKind = "info"): void {
    activity = [
      {
        message,
        kind,
        time: new Date().toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" }),
      },
      ...activity,
    ].slice(0, 8);
  }

  // ── wallet registration & connection ────────────────────────────────────────
  function registerWallet(wallet: WalletRegistration): void {
    const existing = walletRegistrations.find((entry) => entry.provider === wallet.provider);
    if (existing && existing.id === "injected" && wallet.id !== "injected") {
      walletRegistrations = walletRegistrations.filter((entry) => entry.id !== "injected");
      if (activeWalletId === "injected") activeWalletId = wallet.id;
    }
    walletRegistrations = [...walletRegistrations.filter((entry) => entry.id !== wallet.id), wallet];
    if (!provider) {
      provider = wallet.provider;
      activeWalletId = wallet.id;
      wireProviderEvents();
    }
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
    const wallet = walletRegistrations.find((entry) => entry.id === walletId);
    if (!wallet || wallet.provider === provider) {
      if (wallet) activeWalletId = wallet.id;
      return;
    }
    unwireProviderEvents();
    provider = wallet.provider;
    activeWalletId = wallet.id;
    resetWallet();
    wireProviderEvents();
    await syncWallet();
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
    setStatus("Wallet disconnected.", "info");
    addActivity("Wallet disconnected", "info");
  }

  async function connectWallet(): Promise<void> {
    if (!provider) {
      setStatus("No browser wallet was found. Install MetaMask or another EIP-1193 wallet.", "warning");
      addActivity("Wallet connection unavailable", "warning");
      return;
    }
    try {
      const addresses = (await provider.request({ method: "eth_requestAccounts" })) as Address[];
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
    const accounts = nextAccount ? [nextAccount] : ((await provider.request({ method: "eth_accounts" })) as Address[]);
    account = accounts[0] ? (getAddress(accounts[0]) as Address) : undefined;
    const rawChainId = (await provider.request({ method: "eth_chainId" })) as string;
    chainId = Number.parseInt(rawChainId, 16);
    currentSafeAddresses = null; // Safe infrastructure is per-chain; re-resolve after a switch
    const activeChain = getSupportedChain(chainId);
    if (activeChain) selectedChainId = activeChain.id;
    walletClient = account ? await createWalletClientForChain(chainId, provider) : undefined;
    readClient = activeChain ? createReadClient(activeChain.id, provider) : createReadClient(selectedChainId);
    restoreSessionDeployment(activeChain?.id ?? selectedChainId);
    if (!deployForm.owner && account) deployForm.owner = account;
    renderConnection();
    await refreshCreateXAvailability();
    await refreshContractState();
  }

  function unwireProviderEvents(): void {
    if (!boundProvider || !boundProviderHandlers) return;
    boundProvider.removeListener?.("accountsChanged", boundProviderHandlers.accountsChanged);
    boundProvider.removeListener?.("chainChanged", boundProviderHandlers.chainChanged);
    boundProvider.removeListener?.("disconnect", boundProviderHandlers.disconnect);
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
    currentProvider.on?.("accountsChanged", accountsChanged);
    currentProvider.on?.("chainChanged", chainChanged);
    currentProvider.on?.("disconnect", disconnect);
  }

  // ── session deployment & rendering helpers ───────────────────────────────────
  const SESSION_DEPLOYMENT_PREFIX = "modular-token.session-deployment.";

  function sessionDeploymentKey(targetChainId: number): string {
    return `${SESSION_DEPLOYMENT_PREFIX}${targetChainId}`;
  }

  function renderContractAddress(): void {
    const configured = CONTRACT_ADDRESS && activeContractAddress && sameAddress(CONTRACT_ADDRESS, activeContractAddress);
    chipLabel = configured ? "Deterministic contract" : "Session deployment";
  }

  function restoreSessionDeployment(targetChainId: number): void {
    activeContractAddress = CONTRACT_ADDRESS;
    try {
      const stored = sessionStorage.getItem(sessionDeploymentKey(targetChainId));
      if (stored && isAddress(stored)) activeContractAddress = getAddress(stored) as Address;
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

  // ── contract writes ──────────────────────────────────────────────────────────
  type GasPayment = {
    adapter: Address;
    destinationChain: string;
    destinationAdapter: string;
    payload: Hex;
  };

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
    const counterpart = topology === "modular" ? bridgeAddress : requireContractAddress();
    if (!counterpart) throw new Error("No bridge module was discovered for this modular core.");
    const [gateway] = await readContractCall(client, {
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
      destinationChain = await readContractCall(client, {
        address: gateway,
        abi: axelarAdapterAbi,
        functionName: "getAxelarChain",
        args: [chainOnly],
      });
      const remoteGateway = await readContractCall(client, {
        address: gateway,
        abi: axelarAdapterAbi,
        functionName: "getRemoteGateway",
        args: [chainOnly],
      });
      destinationAdapter = getAddress(`0x${remoteGateway.slice(-40)}`);
    } catch {
      throw new Error("The link gateway for that chain is not the Axelar adapter; gas prepayment is unavailable.");
    }
    const tokenPayload = topology === "modular"
      ? encodeAbiParameters(
          [{ type: "bytes" }, { type: "bytes" }, { type: "uint256" }, { type: "address" }],
          [formatEvmV1(chainId, from), recipient, amount, requireContractAddress()],
        )
      : encodeAbiParameters(
          [{ type: "bytes" }, { type: "bytes" }, { type: "uint256" }],
          [formatEvmV1(chainId, from), recipient, amount],
        );
    const payload = encodeAbiParameters(
      [{ type: "bytes" }, { type: "bytes" }, { type: "bytes" }],
      [formatEvmV1(chainId, counterpart), to, tokenPayload],
    );
    return { adapter: gateway, destinationChain, destinationAdapter, payload };
  }

  async function submitGasPayment(payment: GasPayment, gasEth: string): Promise<Hash> {
    const { client, sender } = assertWriteReady();
    const value = parseEther(gasEth || "0.0005");
    if (value <= 0n) throw new Error("Gas amount must be a positive native-token value.");
    const c = new Contract(GAS_SERVICE_ADDRESS, axelarGasServiceAbi as never, client);
    const pay = c.getFunction("payNativeGasForContractCall") as (...a: unknown[]) => Promise<{ hash: string }>;
    return (await pay(
      payment.adapter, payment.destinationChain, payment.destinationAdapter, payment.payload, sender,
      { value },
    )).hash as Hash;
  }

  async function writeCall(
    address: Address,
    abi: readonly unknown[],
    functionName: string,
    args: readonly unknown[],
  ): Promise<Hash> {
    const { client, sender } = assertWriteReady();
    const chain = getSupportedChain(chainId);
    if (!chain) throw new Error(`Unsupported chain ${chainId}.`);
    const context = createDirectContext({ signer: client, chainId: chain?.id ?? 0 });
    // Cast the whole params object: viem's generic inference can't resolve
    // per-field `never` casts, and the dashboard handles ABIs as opaque blobs.
    const data = encodeFunctionData({ abi, functionName, args } as never);
    for await (const event of context.execute([{ to: address, data }])) {
      if (event.phase === "submitted") return event.txHash;
      if (event.phase === "failed") throw event.error;
    }
    throw new Error("Execution finished without submitting a transaction.");
  }

  async function writeContract(functionName: string, args: readonly unknown[]): Promise<Hash> {
    return writeCall(requireContractAddress(), tokenAbi, functionName, args);
  }

  async function writeBridge(functionName: string, args: readonly unknown[]): Promise<Hash> {
    if (!bridgeAddress) throw new Error("No bridge module was discovered for this modular core.");
    return writeCall(bridgeAddress, bridgeModuleAbi, functionName, args);
  }

  async function waitForTransaction(hash: Hash, client = readClient): Promise<void> {
    if (!client) return;
    const receipt = (await client.waitForTransaction(hash)) as { status: number } | null;
    if (receipt && receipt.status !== 1) throw new Error("The transaction was reverted.");
  }

  async function runTransaction(
    formId: string,
    description: string,
    action: () => Promise<Hash>,
  ): Promise<boolean> {
    busyForm = formId;
    try {
      const confirmationClient = readClient;
      const hash = await action();
      setStatus(`${description} submitted: ${shortenAddress(hash, 10)}`, "info");
      addActivity(`${description} submitted (${shortenAddress(hash, 10)})`, "info");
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
      busyForm = null;
    }
  }

  // ── deploy panel ─────────────────────────────────────────────────────────────
  const SOURCIFY_CHAIN_IDS = new Set([1, 10, 42161, 8453]);

  function updateDeployControls(): void {
    const sameNetwork = lastDeployment?.chainId === chainId;
    useDeploymentDisabled = !sameNetwork;
    verifyDisabled = !sameNetwork || !SOURCIFY_CHAIN_IDS.has(chainId ?? 0);
    updateDeployPreview();
  }

  function updateDeployPreview(): void {
    const ownerValue = deployForm.owner.trim();
    const saltText = deployForm.salt || DEFAULT_TOKEN_SALT;
    const name = deployForm.name || DEFAULT_TOKEN_NAME;
    const symbol = deployForm.symbol || DEFAULT_TOKEN_SYMBOL;
    if (!ownerValue || !isAddress(ownerValue)) {
      deployPredicted = "Enter a valid owner to preview the deployment address.";
      return;
    }
    if (createXAvailable === undefined) {
      deployPredicted = "Checking whether CreateX is deployed on this network…";
      return;
    }
    if (!createXAvailable) {
      deployPredicted = "CreateX not found on this network; direct CREATE will return the address after confirmation.";
      return;
    }
    try {
      const salt = saltFromText(saltText);
      const initCode = buildInitCode(TOKEN_CREATION_BYTECODE, getAddress(ownerValue) as Address, name, symbol, wethForChain(chainId ?? 1));
      deployPredicted = `Predicted address: ${predictCreateXAddress(initCode, salt)}`;
    } catch (error) {
      deployPredicted = getErrorMessage(error);
    }
  }

  /** Live owner-field classification: EOA / Safe (N-of-M) / other contract / zero. */
  async function classifyDeployOwner(): Promise<void> {
    const token = ++ownerClassifyToken;
    const render = (text: string, tone: "info" | "error" = "info") => {
      if (token !== ownerClassifyToken) return; // superseded by a newer input
      deployOwnerStatus = text;
      deployOwnerTone = tone;
    };
    const value = deployForm.owner.trim();
    if (!value || !isAddress(value)) return render("");
    const client = readClient;
    if (!client) return render("Connect to a network to verify this owner address.");
    try {
      const status = await classifyOwnerAddress(client, getAddress(value) as Address);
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

  function parseSafeOwners(value: string): Address[] {
    const parts = value.split(/[\s,]+/).filter(Boolean);
    if (parts.length === 0) throw new Error("Enter at least one Safe owner address.");
    const owners = parts.map((part, index) => parseAddress(part, `Safe owner ${index + 1}`));
    return [...new Set(owners.map((a) => a.toLowerCase() as Address))].map((a) => getAddress(a) as Address);
  }

  function validatedSafeInputs(): { owners: Address[]; threshold: number; saltNonce: bigint; addresses: SafeDeploymentAddresses } {
    const addresses = resolveSafeAddresses();
    const owners = parseSafeOwners(deployForm.safeOwners);
    const threshold = Number(deployForm.safeThreshold);
    if (!Number.isSafeInteger(threshold) || threshold < 1 || threshold > owners.length) {
      throw new Error(`Threshold must be between 1 and the number of owners (${owners.length}).`);
    }
    const saltNonce = parseUint(String(deployForm.safeSaltNonce), "Salt nonce");
    return { owners, threshold, saltNonce, addresses };
  }

  async function fetchProxyCreationCode(addresses: SafeDeploymentAddresses): Promise<Hex> {
    const client = readClient;
    if (!client) throw new Error("Connect to a network before creating a Safe.");
    return (await readContractCall(client, {
      address: addresses.proxyFactory,
      abi: [{ name: "proxyCreationCode", type: "function", stateMutability: "pure", inputs: [], outputs: [{ type: "bytes" }] }] as const,
      functionName: "proxyCreationCode",
    })) as Hex;
  }

  /** Predicts the new Safe's address from the form inputs; needs a read client. */
  async function previewSafeAddress(): Promise<Address> {
    const { owners, threshold, saltNonce, addresses } = validatedSafeInputs();
    const initializer = buildSafeSetupInitializer(owners, threshold, addresses.fallbackHandler);
    const proxyCreationCode = await fetchProxyCreationCode(addresses);
    return predictSafeAddress(addresses.proxyFactory, addresses.singleton, proxyCreationCode, initializer, saltNonce);
  }

  /** Deploys the Safe via SafeProxyFactory.createProxyWithNonce and adopts it as owner. */
  async function createSafeFromPanel(): Promise<void> {
    if (!provider || !walletClient || !account) throw new Error("Connect a wallet before creating a Safe.");
    const { owners, threshold, saltNonce, addresses } = validatedSafeInputs();
    const initializer = buildSafeSetupInitializer(owners, threshold, addresses.fallbackHandler);
    const callData = buildCreateSafeCalldata(addresses.singleton, initializer, saltNonce);
    const predicted = predictSafeAddress(
      addresses.proxyFactory,
      addresses.singleton,
      await fetchProxyCreationCode(addresses),
      initializer,
      saltNonce,
    );
    const hash = (await walletClient.sendTransaction({
      to: addresses.proxyFactory,
      data: callData,
    })).hash as Hash;
    setStatus(`Safe creation submitted: ${shortenAddress(hash, 10)}`, "info");
    await readClient?.waitForTransaction(hash);
    deployForm.owner = predicted;
    safePredicted = `Safe deployed at ${predicted} — set as owner.`;
    setStatus(`Safe created at ${predicted} and set as the deployment owner.`, "success");
    addActivity(`Safe ${predicted} created (owners: ${owners.length}, threshold: ${threshold})`, "success");
    void classifyDeployOwner();
    updateDeployPreview();
  }

  async function onSafeFieldInput(): Promise<void> {
    const token = ++safePreviewToken;
    if (!deployForm.safeOwners.trim()) {
      safePredicted = "";
      return;
    }
    try {
      const predicted = await previewSafeAddress();
      if (token === safePreviewToken) safePredicted = `Predicted Safe address: ${predicted}`;
    } catch (error) {
      // Preview failures are non-fatal; show the reason but let the user continue.
      if (token === safePreviewToken) safePredicted = getErrorMessage(error);
    }
  }

  async function onCreateSafeClick(): Promise<void> {
    try {
      await createSafeFromPanel();
    } catch (error) {
      const message = getErrorMessage(error);
      safePredicted = message;
      setStatus(message, "error");
    }
  }

  interface DeployGasReport {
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
  }

  /** Loads the committed estimator output (estimate-gas.sh) for the deploy panel hint. */
  async function loadDeployGasReport(): Promise<void> {
    try {
      const response = await fetch("/deploy-gas.json");
      if (response.ok) deployGasReport = (await response.json()) as DeployGasReport;
    } catch {
      deployGasReport = undefined;
    }
    renderDeployEstimate();
  }

  function renderDeployEstimate(): void {
    const chain = deployGasReport?.chains.find((entry) => entry.chainId === (chainId ?? selectedChainId));
    if (!deployGasReport || !chain) {
      deployEstimate = "";
      return;
    }
    deployEstimate =
      `Measured ${deployGasReport.generatedAt}: fresh deploy ≈ ${chain.legacy.fresh.native} ETH (legacy) / ${chain.modular.fresh.native} ETH (modular full) / ${chain.modular.minimal.fresh.native} ETH (modular minimal). Reusing an existing permissionless deployment costs 0 deployment gas.`;
  }

  async function refreshCreateXAvailability(): Promise<void> {
    const client = readClient;
    createXAvailable = undefined;
    if (client) {
      try {
        const code = await client.getCode(CREATEX_ADDRESS);
        createXAvailable = Boolean(code && code !== "0x");
      } catch {
        createXAvailable = undefined;
      }
    }
    if (createXAvailable) {
      deployMode = "CreateX available · deterministic";
      deployExplainer = "CreateX is available. With the Forge defaults and this owner, the predicted address matches script/Deploy.s.sol.";
    } else if (createXAvailable === false) {
      deployMode = "Direct CREATE fallback";
      deployExplainer = "CreateX is not deployed on this network (normal for Anvil); the wallet will deploy the same Forge bytecode directly.";
    } else {
      deployMode = "Unable to check CreateX";
      deployExplainer = "The network RPC could not confirm CreateX. Deployment is disabled until that check succeeds.";
    }
    renderPrivacyGate();
    updateDeployControls();
  }

  /** Private deployment is offered only where RAILGUN exists (not Optimism). */
  function renderPrivacyGate(): void {
    const supported = isPrivacySupported(chainId);
    privacyHelpHidden = supported;
    privacyHelpText = supported
      ? ""
      : "Private deployment is unavailable on this network (RAILGUN covers Ethereum, BNB Chain, Polygon, Arbitrum and Base — not Optimism).";
    if (!supported && deployForm.executionMode !== "direct") deployForm.executionMode = "direct";
  }

  function renderDeploymentResult(result: DeploymentResult): void {
    deployResult = { address: result.address, hash: result.hash, viaCreateX: result.viaCreateX };
    useDeploymentDisabled = false;
    verifyDisabled = result.chainId !== chainId || !SOURCIFY_CHAIN_IDS.has(chainId ?? 0);
  }

  async function verifyDeployment(): Promise<void> {
    const result = lastDeployment;
    if (!result || !chainId || result.chainId !== chainId || !SOURCIFY_CHAIN_IDS.has(chainId)) {
      verifyResult = result && result.chainId !== chainId
        ? `Switch back to chain ${result.chainId} to verify this deployment.`
        : "Sourcify does not support this network or no deployment is available.";
      return;
    }
    verifyDisabled = true;
    verifyResult = "Submitting source files to Sourcify…";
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
      const submitted = (await submission.json()) as { verificationId?: string; message?: string; error?: string };
      if (!submission.ok || !submitted.verificationId) {
        throw new Error(submitted.message ?? submitted.error ?? "Sourcify rejected the verification request.");
      }

      verifyResult = `Verification submitted (${submitted.verificationId}). Checking result…`;
      for (let attempt = 0; attempt < 10; attempt += 1) {
        await new Promise((resolve) => window.setTimeout(resolve, 2_000));
        const statusResponse = await fetch(`https://sourcify.dev/server/v2/verify/${submitted.verificationId}`);
        const status = (await statusResponse.json()) as {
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
          verifyResult = `Sourcify result: ${match}.`;
          setStatus(`Source verification completed: ${match}.`, "success");
          return;
        }
        if (/fail|error|rejected/i.test(state)) throw new Error(status.message ?? status.error ?? `Sourcify ${state}.`);
      }
      verifyResult = `Verification is still processing. Ticket: ${submitted.verificationId}`;
    } catch (error) {
      verifyResult = getErrorMessage(error);
      setStatus(`Verification unavailable: ${getErrorMessage(error)}`, "warning");
    } finally {
      verifyDisabled = !lastDeployment || lastDeployment.chainId !== chainId || !SOURCIFY_CHAIN_IDS.has(chainId ?? 0);
    }
  }

  // ── deployment flows (wallet + RAILGUN modes) ────────────────────────────────
  type DeploymentCall = { to?: Address; data: Hex };

  const RELAY_POLL_MS = 5_000;
  const RELAY_WAIT_MS = 20 * 60_000;
  const GAS_BUFFER_WEI = 100_000_000_000_000n;

  interface RelayQuote {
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
  }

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
    const quote = (await response.json()) as RelayQuote;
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
        return { chain, balance: await client.getBalance(sender) };
      } catch {
        return undefined;
      }
    }))).filter((candidate): candidate is { chain: (typeof SUPPORTED_CHAINS)[number]; balance: bigint } => candidate !== undefined)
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
          const hash = (await walletClient.sendTransaction({
            to: parseAddress(data.to, "Relay transaction target"),
            data: parseBytes(data.data ?? "0x", "Relay transaction data"),
            value: BigInt(data.value ?? "0"),
          })).hash as Hash;
          setStatus(`Relay gas swap submitted: ${shortenAddress(hash, 10)}`, "info");
          addActivity(`Relay gas swap submitted (${shortenAddress(hash, 10)})`, "info");
          await waitForTransaction(hash, readClient);
        }
      }

      const started = Date.now();
      while (Date.now() - started < RELAY_WAIT_MS) {
        const balance = await targetClient.getBalance(sender);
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

    const gasEstimate = await targetClient.estimateGas({ from: sender, to: deploymentCall.to as string, data: deploymentCall.data });
    const gasPrice = (await targetClient.getFeeData()).gasPrice ?? 0n;
    const estimatedCost = gasEstimate * gasPrice;
    const requiredBalance = estimatedCost + estimatedCost / 5n + GAS_BUFFER_WEI;
    const balance = await targetClient.getBalance(sender);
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
    ]) as Hex;

    // 1. The primed forwarder: vanilla CREATE2 with constant initcode (per deployer), so
    // the user-facing address is identical on every chain.
    let proxyAddress: Address | undefined;
    if (createXAvailable) {
      proxyAddress = predictCreateXAddress(proxyInit, proxySalt);
      const existing = await client.getCode(proxyAddress);
      if (!existing || existing === "0x") {
        const call: DeploymentCall = {
          to: CREATEX_ADDRESS,
          data: encodeFunctionData({ abi: createXAbi, functionName: "deployCreate2", args: [proxySalt, proxyInit] }),
        };
        await ensureDeploymentGas(targetChain.id, call);
        const hash = (await new Contract(CREATEX_ADDRESS, createXAbi as never, walletClient)
          .deployCreate2(proxySalt, proxyInit)).hash as Hash;
        setStatus(`${label} proxy submitted: ${shortenAddress(hash, 10)}`, "info");
        await waitForTransaction(hash, client);
      }
    } else {
      const call: DeploymentCall = { data: proxyInit };
      await ensureDeploymentGas(targetChain.id, call);
      const hash = (await walletClient.sendTransaction({ data: proxyInit })).hash as Hash;
      setStatus(`${label} proxy submitted: ${shortenAddress(hash, 10)}`, "info");
      const receipt = (await client.waitForTransaction(hash)) as { status: number; contractAddress: string | null } | null;
      if (receipt && receipt.status !== 1) throw new Error(`The ${label} proxy deployment was reverted.`);
      if (!receipt?.contractAddress) throw new Error(`The ${label} proxy receipt had no contract address.`);
      proxyAddress = receipt.contractAddress as Address;
    }

    // 2. Prime: the proxy CREATEs the implementation itself with the chain-specific
    // (WETH) and user (owner/authority, brand) configuration.
    const primed = await readContractCall(client, {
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
    const hash = (await new Contract(proxyAddress, primedForwarderAbi as never, walletClient)
      .prime(creationCode, config)).hash as Hash;
    setStatus(`${label} priming submitted: ${shortenAddress(hash, 10)}`, "info");
    const receipt = (await client.waitForTransaction(hash)) as { status: number } | null;
    if (receipt && receipt.status !== 1) throw new Error(`The ${label} priming was reverted.`);
    const code = await client.getCode(proxyAddress);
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
      const existing = await client.getCode(authority);
      if (!existing || existing === "0x") {
        const call: DeploymentCall = {
          to: CREATEX_ADDRESS,
          data: encodeFunctionData({ abi: createXAbi, functionName: "deployCreate2", args: [AUTHORITY_SALT, authorityInit] }),
        };
        await ensureDeploymentGas(targetChain.id, call);
        const hash = (await new Contract(CREATEX_ADDRESS, createXAbi as never, walletClient)
          .deployCreate2(AUTHORITY_SALT, authorityInit)).hash as Hash;
        setStatus(`Authority module submitted: ${shortenAddress(hash, 10)}`, "info");
        await waitForTransaction(hash, client);
      }
    } else {
      const call: DeploymentCall = { data: authorityInit };
      await ensureDeploymentGas(targetChain.id, call);
      const hash = (await walletClient.sendTransaction({ data: authorityInit })).hash as Hash;
      setStatus(`Authority module submitted: ${shortenAddress(hash, 10)})`, "info");
      const receipt = (await client.waitForTransaction(hash)) as { status: number; contractAddress: string | null } | null;
      if (receipt && receipt.status !== 1) throw new Error("The authority deployment was reverted.");
      if (!receipt?.contractAddress) throw new Error("The authority receipt had no contract address.");
      authority = receipt.contractAddress as Address;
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

  async function deployFromWallet(): Promise<void> {
    const targetChain = getSupportedChain(chainId);
    if (!walletClient || !account || !targetChain) {
      throw new Error("Connect a wallet on a supported network before deploying.");
    }
    const owner = parseAddress(deployForm.owner.trim(), "Owner");
    const saltText = deployForm.salt.trim();
    const name = deployForm.name.trim();
    const symbol = deployForm.symbol.trim();
    if (createXAvailable === undefined) {
      throw new Error("CreateX availability has not been confirmed by the selected network.");
    }

    const modular = deployForm.topology === "modular";
    const perChain = deployForm.perchain;

    // Privacy mode: RAILGUN funds an ephemeral deployer, and the unchanged
    // deployment flow runs from it (same salts, same canonical addresses).

    // Fully-private mode: Relay Adapt executes the whole batch (deploy + prime
    // with a one-time deployer key's signature) — nothing the user controls
    // appears on-chain; addresses are precomputed before anything is sent.
    if (deployForm.executionMode === "railgun-full") {
      if (!isPrivacySupported(chainId)) {
        throw new Error("Fully-private deployment is not available on this network (RAILGUN covers Ethereum, BNB Chain, Polygon, Arbitrum and Base).");
      }
      if (!provider || !readClient || !walletClient || !account) {
        throw new Error("Connect a wallet before deploying.");
      }
      const rpcUrl = getRpcUrl(targetChain.id);
      if (!rpcUrl) throw new Error("Fully-private deployment needs a configured RPC URL for this network.");
      const deployerKey = Wallet.createRandom().privateKey as Hex;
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
        provider: provider!,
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

    if (deployForm.executionMode === "railgun") {
      if (!isPrivacySupported(chainId)) {
        throw new Error("Private deployment is not available on this network (RAILGUN covers Ethereum, BNB Chain, Polygon, Arbitrum and Base).");
      }
      if (!provider || !readClient) throw new Error("Connect a wallet before deploying.");
      const rpcUrl = getRpcUrl(targetChain.id);
      if (!rpcUrl) throw new Error("Private deployment needs a configured RPC URL for this network.");
      const funding = await resolveRailgunFunding(targetChain, {
        rpcUrl,
        provider: provider!,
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

  async function onDeploySubmit(): Promise<void> {
    if (busyForm) return;
    busyForm = "deploy-form";
    try {
      await deployFromWallet();
    } catch (error) {
      const message = getErrorMessage(error);
      setStatus(message, "error");
      addActivity(`Token deployment failed: ${message}`, "error");
    } finally {
      busyForm = null;
      updateDeployControls();
    }
  }

  async function useDeployment(): Promise<void> {
    if (!lastDeployment) return;
    setActiveContract(lastDeployment.address);
    setStatus("Dashboard now uses this deployment for the current session.", "success");
    addActivity(`Using token ${shortenAddress(lastDeployment.address)}`, "success");
    await refreshContractState();
  }

  // ── contract state refresh & summaries ───────────────────────────────────────
  const ADD_MARGIN_SELECTOR: Hex = "0x0a3b0a4f";

  async function discoverBridge(client: ReadClient, core: Address): Promise<Address | undefined> {
    try {
      // Forwarded proxies emit events from the implementation, not the user-facing
      // address: read implementation() and query logs there too.
      const eventSources = [core];
      const impl = await readContractCall(client, { address: core, abi: primedForwarderAbi, functionName: "implementation" })
        .catch(() => undefined);
      if (impl && impl !== zeroAddress && !sameAddress(impl, core)) eventSources.push(impl);
      const moduleRegisteredIface = new Interface(["event ModuleRegistered(address indexed module, uint256 capabilities)"]);
      const logs = (await client.getLogs({
        address: eventSources,
        topics: [moduleRegisteredIface.getEvent("ModuleRegistered")!.topicHash],
        fromBlock: 0n,
      })) as { topics: string[]; data: string }[];
      for (const log of logs) {
        const module = moduleRegisteredIface.parseLog(log)?.args.module as Address | undefined;
        if (!module) continue;
        try {
          const capabilities = await readContractCall(client, {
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
    ownerAddress = undefined;
    topology = undefined;
    authorityAddress = undefined;
    authorityOwner = undefined;
    moduleSetFinalized = false;
    bridgeAddress = undefined;
    authorityAuthorized = false;
    authorityIsNull = false;
    if (!activeContractAddress || !readClient) {
      renderOwnerSummary();
      renderOwnerActions();
      return;
    }

    const client = readClient;
    const address = activeContractAddress;
    const results = await Promise.allSettled([
      readContractCall(client, { address, abi: tokenAbi, functionName: "name" }),
      readContractCall(client, { address, abi: tokenAbi, functionName: "symbol" }),
      readContractCall(client, { address, abi: tokenAbi, functionName: "decimals" }),
      readContractCall(client, { address, abi: tokenAbi, functionName: "totalSupply" }),
      readContractCall(client, { address, abi: tokenAbi, functionName: "owner" }),
      readContractCall(client, { address, abi: modularCoreAbi, functionName: "authority" }),
      account
        ? readContractCall(client, { address, abi: tokenAbi, functionName: "balanceOf", args: [account] })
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
        readContractCall(client, { address, abi: modularCoreAbi, functionName: "moduleSetFinalized" }),
        readContractCall(client, { address: chainAuthority, abi: authorityAbi, functionName: "ownerOf", args: [address] }),
        account
          ? readContractCall(client, {
              address: chainAuthority,
              abi: authorityAbi,
              functionName: "isAuthorized",
              args: [address, account, ADD_MARGIN_SELECTOR, encodeFunctionData({ abi: modularCoreAbi, functionName: "addMargin", args: [zeroAddress, 0n] })],
            })
          : Promise.resolve(false),
        discoverBridge(client, address),
        readContractCall(client, { address: chainAuthority, abi: authorityAbi, functionName: "isNullAuthority" }),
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

    renderOwnerSummary();
    renderOwnerActions();
    if (totalSupply !== undefined) totalSupplyText = formatTokenAmount(totalSupply);
    if (balance !== undefined) accountBalanceText = `${formatTokenAmount(balance)} ${tokenSymbol}`;
    tokenSymbolDetail = tokenSymbol;
    tokenDecimalsText = `Decimals: ${tokenDecimals}`;

    const readFailed = results.slice(0, 5).every((result) => result.status === "rejected");
    if (readFailed) {
      setStatus("Unable to read this contract on the current network.", "warning");
    } else {
      setNotice(configNotice, undefined);
    }
  }

  function renderOwnerSummary(): void {
    if (topology === "modular" && authorityAddress) {
      ownerLabel = "Authority module";
      ownerAddressText = shortenAddress(authorityAddress);
      ownerAddressTitle = authorityAddress;
      const permissionless = authorityIsNull;
      const mode = permissionless ? "permissionless (null authority)" : authorityOwner ? `owned by ${shortenAddress(authorityOwner)}` : "custom authority";
      const finalized = moduleSetFinalized ? " · module set finalized" : "";
      const bridge = bridgeAddress ? ` · bridge ${shortenAddress(bridgeAddress)}` : "";
      ownerStatus = `${mode}${finalized}${bridge}`;
      if (authorityOwner && readClient) void describeOwnerIdentity(authorityOwner);
      return;
    }
    ownerLabel = "Contract owner";
    if (ownerAddress) {
      ownerAddressText = shortenAddress(ownerAddress);
      ownerAddressTitle = ownerAddress;
      if (readClient) void describeOwnerIdentity(ownerAddress);
    } else {
      ownerAddressText = "Unavailable";
      ownerAddressTitle = "";
      ownerStatus = "Ownership is checked on-chain";
    }
  }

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
        ownerStatus = ownerStatus.replace(/ · Safe.*$/, "") + ` · Safe ${count}-of-${status.threshold}`;
      } else if (status.kind === "eoa") {
        ownerStatus = ownerStatus + " · EOA";
      } else if (status.kind === "contract") {
        ownerStatus = ownerStatus + " · custom contract";
      }
    } catch {
      // identity enrichment is best-effort
    }
  }

  function renderOwnerActions(): void {
    legacyOnlyHidden = topology === "modular";
    modularOnlyHidden = topology !== "modular";

    if (!isAdmin) {
      ownerPanelVisible = false;
      if (topology === "modular") {
        ownerStatus = authorityIsNull
          ? "Permissionless: null authority"
          : "Connected wallet is not authorized by the authority module";
      } else {
        ownerStatus = ownerAddress ? "Connected wallet is not the owner" : "Ownership is checked on-chain";
      }
      return;
    }

    ownerPanelVisible = true;
    // In modular mode the authority summary (mode, finalized, bridge) stays visible;
    // the admin panel's own badge carries the authorization state.
    if (topology !== "modular") ownerStatus = "Connected wallet is the owner";
  }

  /** The vanilla renderConnection: wallet label, pill, balances, chain notice. */
  function renderConnection(): void {
    const activeChain = getSupportedChain(chainId);
    if (account) {
      connectLabel = `Connected ${shortenAddress(account)}`;
      connectTitle = "Reconnect or choose another account";
      networkPill = activeChain ? activeChain.name : `Unsupported chain ${chainId}`;
      accountAddressText = shortenAddress(account);
      accountAddressTitle = account;
    } else {
      connectLabel = "Connect wallet";
      connectTitle = "Connect a browser wallet";
      networkPill = `Viewing ${getSupportedChain(selectedChainId)?.name ?? "deployed network"}`;
      accountAddressText = "No wallet connected";
      accountAddressTitle = "";
      accountBalanceText = "—";
    }

    if (account && !activeChain) {
      setNotice(chainNotice, `This wallet is on chain ${chainId}, which is not one of the deployed networks. Choose a network above to switch.`, "warning");
      networkPillWrong = true;
    } else {
      setNotice(chainNotice, undefined);
      networkPillWrong = false;
    }
  }

  // ── network switching ────────────────────────────────────────────────────────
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

  async function copyAddress(): Promise<void> {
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
  }

  function clearActivity(): void {
    activity = [];
    activityEmpty = "No activity in this session.";
  }

  // ── form submit handlers (the vanilla attachReadHandlers/attachPublicHandlers/
  // attachOwnerHandlers, reading from bound state instead of FormData) ─────────
  async function onBalanceSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    try {
      const client = getConfiguredClient();
      const address = parseAddress(balanceForm.account.trim(), "Account");
      const value = await readContractCall(client, { address: requireContractAddress(), abi: tokenAbi, functionName: "balanceOf", args: [address] });
      balanceResult = `${formatTokenAmount(value)} ${tokenSymbol} (${value.toString()} base units)`;
    } catch (error) {
      balanceResult = getErrorMessage(error);
    }
  }

  async function onAllowanceSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    try {
      const client = getConfiguredClient();
      const owner = parseAddress(allowanceForm.owner.trim(), "Token owner");
      const spender = parseAddress(allowanceForm.spender.trim(), "Spender");
      const value = await readContractCall(client, { address: requireContractAddress(), abi: tokenAbi, functionName: "allowance", args: [owner, spender] });
      allowanceResult = `${formatTokenAmount(value)} ${tokenSymbol} (${value.toString()} base units)`;
    } catch (error) {
      allowanceResult = getErrorMessage(error);
    }
  }

  async function onLinkSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    try {
      const client = getConfiguredClient();
      const chain = parseBytes(linkForm.chain.trim(), "Chain identifier");
      const [gateway, counterpart] = await readContractCall(client, { address: requireContractAddress(), abi: tokenAbi, functionName: "getLink", args: [chain] });
      linkResult = { gateway: String(gateway), counterpart: String(counterpart) };
      linkError = "";
    } catch (error) {
      linkResult = null;
      linkError = getErrorMessage(error);
    }
  }

  async function onApproveSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    await runTransaction("approve-form", "Approve", () => writeContract("approve", [
      parseAddress(approveForm.spender.trim(), "Spender"),
      parseTokenAmount(approveForm.amount.trim()),
    ]));
  }

  async function onTransferSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    await runTransaction("transfer-form", "Transfer", () => writeContract("transfer", [
      parseAddress(transferForm.to.trim(), "Recipient"),
      parseTokenAmount(transferForm.amount.trim()),
    ]));
  }

  async function onTransferFromSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    await runTransaction("transfer-from-form", "Transfer from", () => writeContract("transferFrom", [
      parseAddress(transferFromForm.from.trim(), "Source"),
      parseAddress(transferFromForm.to.trim(), "Recipient"),
      parseTokenAmount(transferFromForm.amount.trim()),
    ]));
  }

  async function onDepositSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    await runTransaction("deposit-form", "Deposit", () => writeContract("deposit", [
      parseAddress(depositForm.token.trim(), "Underlying token"),
      parseUint(depositForm.amount.trim(), "Amount"),
      parseAddress(depositForm.target.trim(), "Target"),
      parseAddress(depositForm.src.trim(), "Source"),
    ]));
  }

  async function onWithdrawSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    const args = [
      parseAddress(withdrawForm.token.trim(), "Underlying token"),
      parseUint(withdrawForm.amount.trim(), "Amount"),
      parseAddress(withdrawForm.target.trim(), "Target"),
    ] as const;
    await runTransaction("withdraw-form", "Withdraw", () =>
      topology === "modular"
        ? writeCall(requireContractAddress(), modularCoreAbi, "withdraw", args)
        : writeContract("widthdraw", args),
    );
  }

  async function onWithdrawApproveSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    const args = [
      parseAddress(withdrawApproveForm.token.trim(), "Underlying token"),
      parseUint(withdrawApproveForm.amount.trim(), "Amount"),
      parseAddress(withdrawApproveForm.target.trim(), "Target / spender"),
    ] as const;
    await runTransaction("withdraw-approve-form", "Withdraw + approve", () =>
      topology === "modular"
        ? writeCall(requireContractAddress(), modularCoreAbi, "withdrawApprove", args)
        : writeContract("widthdrawApprove", args),
    );
  }

  async function onCrosschainSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    let gas: { payment: GasPayment; gasEth: string } | undefined;
    try {
      const { sender } = assertWriteReady();
      const amount = parseTokenAmount(crosschainForm.amount.trim());
      const destChainId = parseChainId(crosschainForm.destChain.trim());
      const recipient = parseAddress(crosschainForm.to.trim(), "Recipient");
      const to = formatEvmV1(destChainId, recipient);
      if (crosschainForm.payGas) {
        gas = { payment: await buildGasPayment(destChainId, sender, to, recipient, amount), gasEth: crosschainForm.gasAmount.trim() };
      }
      const sent = await runTransaction("crosschain-form", "Cross-chain transfer", () =>
        topology === "modular"
          ? writeBridge("crosschainTransfer", [requireContractAddress(), to, amount])
          : writeContract("crosschainTransfer", [to, amount]),
      );
      if (sent && gas) {
        await runTransaction("crosschain-form", "Destination gas payment", () => submitGasPayment(gas!.payment, gas!.gasEth));
      }
    } catch (error) {
      const message = getErrorMessage(error);
      setStatus(message, "error");
      addActivity(`Cross-chain transfer failed: ${message}`, "error");
    }
  }

  async function onCrosschainFromSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    let gas: { payment: GasPayment; gasEth: string } | undefined;
    try {
      assertWriteReady();
      const from = parseAddress(crosschainFromForm.from.trim(), "Source");
      const amount = parseTokenAmount(crosschainFromForm.amount.trim());
      const destChainId = parseChainId(crosschainFromForm.destChain.trim());
      const recipient = parseAddress(crosschainFromForm.to.trim(), "Recipient");
      const to = formatEvmV1(destChainId, recipient);
      if (crosschainFromForm.payGas) {
        gas = { payment: await buildGasPayment(destChainId, from, to, recipient, amount), gasEth: crosschainFromForm.gasAmount.trim() };
      }
      const sent = await runTransaction("crosschain-from-form", "Cross-chain transfer from", () =>
        topology === "modular"
          ? writeBridge("crosschainTransferFrom", [requireContractAddress(), from, to, amount])
          : writeContract("crosschainTransferFrom", [from, to, amount]),
      );
      if (sent && gas) {
        await runTransaction("crosschain-from-form", "Destination gas payment", () => submitGasPayment(gas!.payment, gas!.gasEth));
      }
    } catch (error) {
      const message = getErrorMessage(error);
      setStatus(message, "error");
      addActivity(`Cross-chain transfer failed: ${message}`, "error");
    }
  }

  async function onReceiveMessageSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    const args = [
      parseBytes32(receiveMessageForm.receiveId.trim(), "Receive ID"),
      parseBytes(receiveMessageForm.sender.trim(), "Sender bytes"),
      parseBytes(receiveMessageForm.payload.trim(), "Payload bytes"),
    ] as const;
    await runTransaction("receive-message-form", "Gateway message", () =>
      topology === "modular"
        ? writeBridge("receiveMessage", args)
        : writeContract("receiveMessage", args),
    );
  }

  async function onAddChainSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    const gateway = parseAddress(addChainForm.gateway.trim(), "Gateway");
    const chain = parseUint(addChainForm.chainId.trim(), "Chain ID");
    await runTransaction("add-chain-form", "Add chain", () =>
      topology === "modular" ? writeBridge("addChain", [gateway, chain]) : writeContract("addChain", [gateway, chain]));
  }

  async function onAddMarginSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    await runTransaction("add-margin-form", "Add margin", () => writeContract("addMargin", [
      parseAddress(addMarginForm.token.trim(), "Underlying token"),
      parseUint(addMarginForm.amount.trim(), "Margin bits"),
    ]));
  }

  async function onSubMarginSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    await runTransaction("sub-margin-form", "Subtract margin", () => writeContract("subMargin", [
      parseAddress(subMarginForm.token.trim(), "Underlying token"),
      parseUint(subMarginForm.amount.trim(), "Margin bits"),
    ]));
  }

  async function onTransferOwnerSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    await runTransaction("transfer-owner-form", "Transfer ownership", () => writeContract("transferOwnership", [
      parseAddress(transferOwnerForm.newOwner.trim(), "New owner"),
    ]));
  }

  async function onRenounceSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    await runTransaction("renounce-form", "Renounce ownership", () => writeContract("renounceOwnership", []));
  }

  async function onSetAuthoritySubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    await runTransaction("set-authority-form", "Set authority", () =>
      writeCall(requireContractAddress(), modularCoreAbi, "setAuthority", [
        parseAddress(setAuthorityForm.next.trim(), "New authority module"),
        // OwnedAuthority-style modules expect abi.encode(owner); the connected account is
        // the sensible default. NullAuthority ignores the payload.
        encodeAbiParameters([{ type: "address" }], [account ?? zeroAddress]),
      ]),
    );
  }

  async function onFinalizeSubmit(event: SubmitEvent): Promise<void> {
    event.preventDefault();
    await runTransaction("finalize-form", "Finalize module set", () =>
      writeCall(requireContractAddress(), modularCoreAbi, "finalizeModuleSet", []),
    );
  }

  function onDeployFieldInput(): void {
    updateDeployPreview();
    void classifyDeployOwner();
  }

  function onExecutionModeChange(): void {
    renderPrivacyGate();
  }

  // ── init (the vanilla initialize()) ──────────────────────────────────────────
  onMount(() => {
    if (!activeContractAddress) {
      setNotice(configNotice, "No contract is configured yet. Connect a wallet and use Deploy Token to create one, or set VITE_TOKEN_ADDRESS and rebuild.", "warning");
      addActivity("Contract address is not configured; deploy mode is available", "warning");
    }

    readClient = createReadClient(selectedChainId);
    restoreSessionDeployment(selectedChainId);
    void loadDeployGasReport();
    if (window.ethereum) {
      registerWallet({ id: "injected", provider: window.ethereum, name: "Browser wallet" });
    }
    window.addEventListener("eip6963:announceProvider", handleAnnounceProvider);
    window.dispatchEvent(new Event("eip6963:requestProvider"));
    wireProviderEvents();

    const urlConfig = deploymentConfigFromSearch(window.location.search);
    deployForm.perchain = urlConfig.perChain === true;
    deployForm.salt = urlConfig.salt;
    deployForm.name = urlConfig.name;
    deployForm.symbol = urlConfig.symbol;
    if (!deployForm.owner && account) deployForm.owner = account;

    void refreshCreateXAvailability();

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
      });
    } else {
      void refreshContractState();
    }

    return () => {
      window.removeEventListener("eip6963:announceProvider", handleAnnounceProvider);
      unwireProviderEvents();
    };
  });
</script>

<div class="page-shell">
  <header class="site-header">
    <a class="brand" href="/" aria-label="Token dashboard home">
      <span class="brand-mark">G</span>
      <span>
        <span class="brand-name" id="brand-name">{tokenName}</span>
        <span class="brand-subtitle">Cross-chain ERC-20 control room</span>
      </span>
    </a>
    <div class="header-actions">
      <label class="wallet-control" for="wallet-select">
        <span>Wallet</span>
        <select id="wallet-select" aria-label="Select wallet" onchange={(e) => void selectWallet((e.currentTarget as HTMLSelectElement).value).catch((error) => {
          setStatus(getErrorMessage(error), "error");
          addActivity(`Wallet selection failed: ${getErrorMessage(error)}`, "error");
        })}>
          <option value="" selected={!activeWalletId}>{walletRegistrations.length > 0 ? "Select wallet" : "No wallet detected"}</option>
          {#each walletOptions as wallet (wallet.id)}
            <option value={wallet.id} selected={wallet.id === activeWalletId}>{wallet.label}</option>
          {/each}
        </select>
      </label>
      <label class="network-control" for="network-select">
        <span>Network</span>
        <select id="network-select" aria-label="Select deployed network" value={String(account ? getSupportedChain(chainId)?.id ?? chainId ?? selectedChainId : selectedChainId)} onchange={(e) => {
          const target = Number((e.currentTarget as HTMLSelectElement).value);
          if (!Number.isSafeInteger(target)) return;
          void switchToChain(target).catch((error) => {
            renderConnection();
            setStatus(getErrorMessage(error), "error");
            addActivity(`Network switch failed: ${getErrorMessage(error)}`, "error");
          });
        }}>
          {#if account && chainId !== undefined && !getSupportedChain(chainId)}
            <option value="" selected>Unsupported chain {chainId}</option>
          {/if}
          {#each SUPPORTED_CHAINS as chain (chain.id)}
            <option value={String(chain.id)}>{chain.name} · {chain.id}</option>
          {/each}
        </select>
      </label>
      <span class="network-pill" class:network-wrong={networkPillWrong} id="network-pill">{networkPill}</span>
      <Button id="connect-button" variant="filled" type="button" title={connectTitle} onclick={() => void connectWallet()}>{connectLabel}</Button>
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
          <span class="chip-label">{chipLabel}</span>
          <code id="contract-address" title={activeContractAddress ?? ""}>{activeContractAddress ?? "Not configured"}</code>
        </span>
        <button class="icon-button" id="copy-address" type="button" aria-label="Copy contract address" title="Copy contract address" onclick={() => void copyAddress()}>⧉</button>
      </div>
    </section>

    <div class="notice" class:hidden={!configNotice.message} class:notice-info={configNotice.kind === "info"} class:notice-success={configNotice.kind === "success"} class:notice-warning={configNotice.kind === "warning"} class:notice-error={configNotice.kind === "error"} id="config-notice" role="status">{configNotice.message}</div>
    <div class="notice" class:hidden={!chainNotice.message} class:notice-info={chainNotice.kind === "info"} class:notice-success={chainNotice.kind === "success"} class:notice-warning={chainNotice.kind === "warning"} class:notice-error={chainNotice.kind === "error"} id="chain-notice" role="status">{chainNotice.message}</div>
    <div class="notice" class:hidden={!statusNotice.message} class:notice-info={statusNotice.kind === "info"} class:notice-success={statusNotice.kind === "success"} class:notice-warning={statusNotice.kind === "warning"} class:notice-error={statusNotice.kind === "error"} id="status-notice" role="status" aria-live="polite">{statusNotice.message}</div>

    <section class="stats-grid" aria-label="Token summary">
      <article class="stat-card stat-card-accent">
        <span class="stat-label">Token</span>
        <strong class="stat-value" id="token-name">{tokenName}</strong>
        <span class="stat-detail" id="token-symbol">{tokenSymbolDetail}</span>
      </article>
      <article class="stat-card">
        <span class="stat-label">Total supply</span>
        <strong class="stat-value" id="total-supply">{totalSupplyText}</strong>
        <span class="stat-detail" id="token-decimals">{tokenDecimalsText}</span>
      </article>
      <article class="stat-card">
        <span class="stat-label">Your balance</span>
        <strong class="stat-value" id="account-balance">{accountBalanceText}</strong>
        <span class="stat-detail" id="account-address" title={accountAddressTitle}>{accountAddressText}</span>
      </article>
      <article class="stat-card">
        <span class="stat-label" id="owner-label">{ownerLabel}</span>
        <strong class="stat-value mono" id="owner-address" title={ownerAddressTitle}>{ownerAddressText}</strong>
        <span class="stat-detail" id="owner-status">{ownerStatus}</span>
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
        <form class="action-card" id="balance-form" onsubmit={onBalanceSubmit}>
          <div class="card-heading"><h3>Balance</h3><span class="function-name">balanceOf</span></div>
          <label>Account <input name="account" type="text" placeholder="0x…" autocomplete="off" required bind:value={balanceForm.account} disabled={!canRead} /></label>
          <Button variant="tonal" type="submit" disabled={!canRead}>Read balance</Button>
          <output class="form-result" id="balance-result" aria-live="polite">{balanceResult}</output>
        </form>
        <form class="action-card" id="allowance-form" onsubmit={onAllowanceSubmit}>
          <div class="card-heading"><h3>Allowance</h3><span class="function-name">allowance</span></div>
          <label>Token owner <input name="owner" type="text" placeholder="0x…" autocomplete="off" required bind:value={allowanceForm.owner} disabled={!canRead} /></label>
          <label>Spender <input name="spender" type="text" placeholder="0x…" autocomplete="off" required bind:value={allowanceForm.spender} disabled={!canRead} /></label>
          <Button variant="tonal" type="submit" disabled={!canRead}>Read allowance</Button>
          <output class="form-result" id="allowance-result" aria-live="polite">{allowanceResult}</output>
        </form>
        <form class="action-card" id="link-form" onsubmit={onLinkSubmit}>
          <div class="card-heading"><h3>Cross-chain link</h3><span class="function-name">getLink</span></div>
          <label>Chain identifier <input name="chain" type="text" placeholder="0x…" autocomplete="off" required bind:value={linkForm.chain} disabled={!canRead} /></label>
          <Button variant="tonal" type="submit" disabled={!canRead}>Read link</Button>
          <output class="form-result result-stack" id="link-result" aria-live="polite">
            {#if linkResult}
              <span>Gateway: {linkResult.gateway}</span>
              <span>Counterpart: {linkResult.counterpart}</span>
            {:else}
              {linkError || "—"}
            {/if}
          </output>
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
        <form class="action-card" id="approve-form" onsubmit={onApproveSubmit}>
          <div class="card-heading"><h3>Approve spender</h3><span class="function-name">approve</span></div>
          <label>Spender <input name="spender" type="text" placeholder="0x…" autocomplete="off" required bind:value={approveForm.spender} disabled={!canWrite} /></label>
          <label>Amount <input name="amount" type="text" inputmode="decimal" placeholder="0.0" required bind:value={approveForm.amount} disabled={!canWrite} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "approve-form"}>Approve</Button>
        </form>
        <form class="action-card" id="transfer-form" onsubmit={onTransferSubmit}>
          <div class="card-heading"><h3>Transfer tokens</h3><span class="function-name">transfer</span></div>
          <label>Recipient <input name="to" type="text" placeholder="0x…" autocomplete="off" required bind:value={transferForm.to} disabled={!canWrite} /></label>
          <label>Amount <input name="amount" type="text" inputmode="decimal" placeholder="0.0" required bind:value={transferForm.amount} disabled={!canWrite} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "transfer-form"}>Transfer</Button>
        </form>
        <form class="action-card" id="transfer-from-form" onsubmit={onTransferFromSubmit}>
          <div class="card-heading"><h3>Transfer from</h3><span class="function-name">transferFrom</span></div>
          <label>From <input name="from" type="text" placeholder="0x…" autocomplete="off" required bind:value={transferFromForm.from} disabled={!canWrite} /></label>
          <label>To <input name="to" type="text" placeholder="0x…" autocomplete="off" required bind:value={transferFromForm.to} disabled={!canWrite} /></label>
          <label>Amount <input name="amount" type="text" inputmode="decimal" placeholder="0.0" required bind:value={transferFromForm.amount} disabled={!canWrite} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "transfer-from-form"}>Transfer from</Button>
        </form>
        <form class="action-card" id="deposit-form" onsubmit={onDepositSubmit}>
          <div class="card-heading"><h3>Deposit underlying</h3><span class="function-name">deposit</span></div>
          <p class="field-help">Amount uses the underlying token's base units. Approve this contract first.</p>
          <label>Underlying token <input name="token" type="text" placeholder="0x…" autocomplete="off" required bind:value={depositForm.token} disabled={!canWrite} /></label>
          <label>Amount <input name="amount" type="text" inputmode="numeric" placeholder="0" required bind:value={depositForm.amount} disabled={!canWrite} /></label>
          <label>Target <input name="target" type="text" placeholder="0x…" autocomplete="off" required bind:value={depositForm.target} disabled={!canWrite} /></label>
          <label>Source <input name="src" type="text" placeholder="0x…" autocomplete="off" required bind:value={depositForm.src} disabled={!canWrite} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "deposit-form"}>Deposit</Button>
        </form>
        <form class="action-card" id="withdraw-form" onsubmit={onWithdrawSubmit}>
          <div class="card-heading"><h3>Withdraw underlying</h3><span class="function-name">widthdraw</span></div>
          <p class="field-help">The contract spells this function <code>widthdraw</code>; amount is in token base units.</p>
          <label>Underlying token <input name="token" type="text" placeholder="0x…" autocomplete="off" required bind:value={withdrawForm.token} disabled={!canWrite} /></label>
          <label>Amount <input name="amount" type="text" inputmode="numeric" placeholder="0" required bind:value={withdrawForm.amount} disabled={!canWrite} /></label>
          <label>Target <input name="target" type="text" placeholder="0x…" autocomplete="off" required bind:value={withdrawForm.target} disabled={!canWrite} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "withdraw-form"}>Withdraw</Button>
        </form>
        <form class="action-card" id="withdraw-approve-form" onsubmit={onWithdrawApproveSubmit}>
          <div class="card-heading"><h3>Withdraw + approve</h3><span class="function-name">widthdrawApprove</span></div>
          <p class="field-help">Burns this token and increases the target's allowance on the underlying token.</p>
          <label>Underlying token <input name="token" type="text" placeholder="0x…" autocomplete="off" required bind:value={withdrawApproveForm.token} disabled={!canWrite} /></label>
          <label>Amount <input name="amount" type="text" inputmode="numeric" placeholder="0" required bind:value={withdrawApproveForm.amount} disabled={!canWrite} /></label>
          <label>Target / spender <input name="target" type="text" placeholder="0x…" autocomplete="off" required bind:value={withdrawApproveForm.target} disabled={!canWrite} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "withdraw-approve-form"}>Withdraw + approve</Button>
        </form>
        <form class="action-card" id="crosschain-form" onsubmit={onCrosschainSubmit}>
          <div class="card-heading"><h3>Cross-chain transfer</h3><span class="function-name">crosschainTransfer</span></div>
          <p class="field-help">Bridges via the chain's ERC-7786 gateway. Destination execution needs prepaid Axelar gas.</p>
          <label>Destination chain ID <input name="destChain" type="text" inputmode="numeric" list="chain-options" placeholder="10" autocomplete="off" required bind:value={crosschainForm.destChain} disabled={!canWrite} /></label>
          <label>Recipient <input name="to" type="text" placeholder="0x…" autocomplete="off" required bind:value={crosschainForm.to} disabled={!canWrite} /></label>
          <label>Amount <input name="amount" type="text" inputmode="decimal" placeholder="0.0" required bind:value={crosschainForm.amount} disabled={!canWrite} /></label>
          <label class="checkbox-label"><input name="payGas" type="checkbox" bind:checked={crosschainForm.payGas} disabled={!canWrite} /> Prepay destination gas (Axelar)</label>
          <label class="gas-amount">Gas amount (native) <input name="gasAmount" type="text" inputmode="decimal" placeholder="0.0005" autocomplete="off" bind:value={crosschainForm.gasAmount} disabled={!canWrite || !crosschainForm.payGas} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "crosschain-form"}>Send cross-chain</Button>
        </form>
        <form class="action-card" id="crosschain-from-form" onsubmit={onCrosschainFromSubmit}>
          <div class="card-heading"><h3>Cross-chain from</h3><span class="function-name">crosschainTransferFrom</span></div>
          <p class="field-help">Requires allowance from the source account.</p>
          <label>From <input name="from" type="text" placeholder="0x…" autocomplete="off" required bind:value={crosschainFromForm.from} disabled={!canWrite} /></label>
          <label>Destination chain ID <input name="destChain" type="text" inputmode="numeric" list="chain-options" placeholder="10" autocomplete="off" required bind:value={crosschainFromForm.destChain} disabled={!canWrite} /></label>
          <label>Recipient <input name="to" type="text" placeholder="0x…" autocomplete="off" required bind:value={crosschainFromForm.to} disabled={!canWrite} /></label>
          <label>Amount <input name="amount" type="text" inputmode="decimal" placeholder="0.0" required bind:value={crosschainFromForm.amount} disabled={!canWrite} /></label>
          <label class="checkbox-label"><input name="payGas" type="checkbox" bind:checked={crosschainFromForm.payGas} disabled={!canWrite} /> Prepay destination gas (Axelar)</label>
          <label class="gas-amount">Gas amount (native) <input name="gasAmount" type="text" inputmode="decimal" placeholder="0.0005" autocomplete="off" bind:value={crosschainFromForm.gasAmount} disabled={!canWrite || !crosschainFromForm.payGas} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "crosschain-from-form"}>Send from</Button>
        </form>
        <form class="action-card" id="receive-message-form" onsubmit={onReceiveMessageSubmit}>
          <div class="card-heading"><h3>Gateway message</h3><span class="function-name">receiveMessage</span></div>
          <p class="field-help">ERC-7786 gateway callback. Direct wallet calls normally revert unless the wallet is an authorized gateway.</p>
          <label>Receive ID <input name="receiveId" type="text" placeholder="0x…" autocomplete="off" required bind:value={receiveMessageForm.receiveId} disabled={!canWrite} /></label>
          <label>Sender bytes <input name="sender" type="text" placeholder="0x…" autocomplete="off" required bind:value={receiveMessageForm.sender} disabled={!canWrite} /></label>
          <label>Payload bytes <input name="payload" type="text" placeholder="0x…" autocomplete="off" required bind:value={receiveMessageForm.payload} disabled={!canWrite} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "receive-message-form"}>Call gateway entrypoint</Button>
        </form>
      </div>
    </section>

    <section class="panel" aria-labelledby="deploy-heading">
      <div class="section-heading">
        <div>
          <p class="eyebrow">Deploy</p>
          <h2 id="deploy-heading">Deploy the token from your wallet</h2>
        </div>
        <span class="section-kicker" id="deploy-mode">{deployMode}</span>
      </div>
      <div class="form-grid form-grid-three">
        <form class="action-card" id="deploy-form" onsubmit={(e) => { e.preventDefault(); void onDeploySubmit(); }}>
          <div class="card-heading"><h3>Deploy Token</h3><span class="function-name">CreateX · CREATE2</span></div>
          <p class="field-help" id="deploy-explainer">{deployExplainer}</p>
          <label>Topology
            <select name="topology" bind:value={deployForm.topology}>
              <option value="legacy" selected>Legacy monolith (Token.sol)</option>
              <option value="modular">Modular core + OwnedAuthority</option>
            </select>
          </label>
          <label>Owner <input name="owner" type="text" placeholder="0x… (wallet, Safe, or any contract that can own)" autocomplete="off" required bind:value={deployForm.owner} oninput={onDeployFieldInput} /></label>
          <p class="field-help" id="deploy-owner-status" aria-live="polite" data-tone={deployOwnerTone}>{deployOwnerStatus}</p>
          <details id="create-safe-box">
            <summary>Or create a new Safe to own this deployment</summary>
            <label>Safe owners (comma-separated addresses)
              <textarea name="safeOwners" rows="2" placeholder="0x…, 0x…" autocomplete="off" bind:value={deployForm.safeOwners} oninput={() => void onSafeFieldInput()}></textarea>
            </label>
            <label>Threshold <input name="safeThreshold" type="number" min="1" step="1" bind:value={deployForm.safeThreshold} oninput={() => void onSafeFieldInput()} /></label>
            <label>Salt nonce <input name="safeSaltNonce" type="number" min="0" step="1" bind:value={deployForm.safeSaltNonce} oninput={() => void onSafeFieldInput()} /></label>
            <output class="form-result" id="safe-predicted" aria-live="polite">{safePredicted}</output>
            <Button variant="tonal" id="create-safe-button" type="button" onclick={() => void onCreateSafeClick()}>Create Safe</Button>
            <p class="field-help">Deploys a Safe (v1.4.1 canonical singletons) through SafeProxyFactory and sets it as the owner above. Private chains and Anvil need a locally-deployed factory via ?safefactory=0x…&safesingleton=0x…&safefallback=0x…</p>
          </details>
          <label>Salt <input name="salt" type="text" autocomplete="off" required bind:value={deployForm.salt} oninput={onDeployFieldInput} /></label>
          <label>Name <input name="name" type="text" required bind:value={deployForm.name} oninput={onDeployFieldInput} /></label>
          <label>Symbol <input name="symbol" type="text" required bind:value={deployForm.symbol} oninput={onDeployFieldInput} /></label>
          <label class="checkbox-label"><input name="perchain" type="checkbox" bind:checked={deployForm.perchain} /> Per-chain config (enable ETH wrapping with this chain's WETH; the deployment then differs per chain)</label>
          <label id="deploy-privacy-label">Execution mode
            <select name="executionMode" id="deploy-execution-mode" bind:value={deployForm.executionMode} onchange={onExecutionModeChange}>
              <option value="direct" selected>Public — your wallet signs and pays</option>
              <option value="railgun" disabled={!privacySupported}>Private via RAILGUN — funded from a shielded balance through an ephemeral deployer</option>
              <option value="railgun-full" disabled={!privacySupported}>Fully private via RAILGUN — Relay Adapt executes the batch; nothing you control appears on-chain</option>
            </select>
          </label>
          <p class="field-help" id="deploy-privacy-help" hidden={privacyHelpHidden}>{privacyHelpText}</p>
          <output class="form-result" id="deploy-predicted" aria-live="polite">{deployPredicted}</output>
          <p class="field-help" id="deploy-estimate">{deployEstimate}</p>
          <Button variant="filled" type="submit" disabled={!deployReady || busyForm === "deploy-form"}>Deploy</Button>
        </form>
        <div class="action-card">
          <div class="card-heading"><h3>Result</h3><span class="function-name">deployment</span></div>
          <output class="form-result result-stack" id="deploy-result" aria-live="polite">
            {#if deployResult}
              <span>Address: {deployResult.address}</span>
              <span>Transaction: {deployResult.hash}</span>
              <span>Method: {deployResult.viaCreateX ? "CreateX deployCreate2" : "direct contract creation"}</span>
            {:else}
              No deployment in this session.
            {/if}
          </output>
          <div class="result-actions">
            <Button variant="tonal" id="use-deployment-button" type="button" disabled={useDeploymentDisabled} onclick={() => void useDeployment()}>Use this deployment</Button>
            <Button variant="tonal" id="verify-button" type="button" disabled={verifyDisabled} onclick={() => void verifyDeployment()}>Verify on Sourcify</Button>
          </div>
          <output class="form-result" id="verify-result" aria-live="polite">{verifyResult}</output>
        </div>
      </div>
    </section>

    <section class="panel owner-panel" class:hidden={!ownerPanelVisible} id="owner-panel" aria-labelledby="owner-heading">
      <div class="section-heading">
        <div>
          <p class="eyebrow eyebrow-owner">Owner access</p>
          <h2 id="owner-heading">Contract administration</h2>
        </div>
        <span class="owner-badge">Owner wallet verified</span>
      </div>
      <p class="owner-intro">These controls are shown only after the connected account matches <code>owner()</code> on-chain.</p>
      <div class="form-grid form-grid-three">
        <form class="action-card owner-card" id="add-chain-form" onsubmit={onAddChainSubmit}>
          <div class="card-heading"><h3>Register chain</h3><span class="function-name">addChain</span></div>
          <label>Gateway <input name="gateway" type="text" placeholder="0x…" autocomplete="off" required bind:value={addChainForm.gateway} disabled={!canWrite} /></label>
          <label>Chain ID <input name="chainId" type="text" inputmode="numeric" placeholder="1" required bind:value={addChainForm.chainId} disabled={!canWrite} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "add-chain-form"}>Add chain</Button>
        </form>
        <form class="action-card owner-card" id="add-margin-form" onsubmit={onAddMarginSubmit}>
          <div class="card-heading"><h3>Add margin</h3><span class="function-name">addMargin</span></div>
          <label>Underlying token <input name="token" type="text" placeholder="0x…" autocomplete="off" required bind:value={addMarginForm.token} disabled={!canWrite} /></label>
          <label>Margin bits <input name="amount" type="text" inputmode="numeric" placeholder="3" required bind:value={addMarginForm.amount} disabled={!canWrite} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "add-margin-form"}>Add margin</Button>
        </form>
        <form class="action-card owner-card" id="sub-margin-form" onsubmit={onSubMarginSubmit}>
          <div class="card-heading"><h3>Subtract margin</h3><span class="function-name">subMargin</span></div>
          <label>Underlying token <input name="token" type="text" placeholder="0x…" autocomplete="off" required bind:value={subMarginForm.token} disabled={!canWrite} /></label>
          <label>Margin bits <input name="amount" type="text" inputmode="numeric" placeholder="1" required bind:value={subMarginForm.amount} disabled={!canWrite} /></label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "sub-margin-form"}>Subtract margin</Button>
        </form>
        <form class="action-card owner-card" id="transfer-owner-form" class:hidden={legacyOnlyHidden} onsubmit={onTransferOwnerSubmit}>
          <div class="card-heading"><h3>Transfer ownership</h3><span class="function-name">transferOwnership</span></div>
          <label>New owner <input name="newOwner" type="text" placeholder="0x…" autocomplete="off" required bind:value={transferOwnerForm.newOwner} disabled={!canWrite} /></label>
          <p class="field-help">The current wallet will lose access after confirmation.</p>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "transfer-owner-form"}>Transfer ownership</Button>
        </form>
        <form class="action-card owner-card danger-card" id="renounce-form" class:hidden={legacyOnlyHidden} onsubmit={onRenounceSubmit}>
          <div class="card-heading"><h3>Renounce ownership</h3><span class="function-name">renounceOwnership</span></div>
          <p class="field-help">This permanently removes the owner and disables all owner-gated functions.</p>
          <label class="checkbox-label"><input name="confirm" type="checkbox" required bind:checked={renounceForm.confirm} /> I understand this cannot be undone.</label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "renounce-form"}>Renounce ownership</Button>
        </form>
        <form class="action-card owner-card" id="set-authority-form" class:hidden={modularOnlyHidden} onsubmit={onSetAuthoritySubmit}>
          <div class="card-heading"><h3>Set authority</h3><span class="function-name">setAuthority</span></div>
          <label>New authority module <input name="next" type="text" placeholder="0x…" autocomplete="off" required bind:value={setAuthorityForm.next} disabled={!canWrite} /></label>
          <p class="field-help">Use the canonical NullAuthority address to renounce: this cannot be undone.</p>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "set-authority-form"}>Set authority</Button>
        </form>
        <form class="action-card owner-card danger-card" id="finalize-form" class:hidden={modularOnlyHidden} onsubmit={onFinalizeSubmit}>
          <div class="card-heading"><h3>Finalize module set</h3><span class="function-name">finalizeModuleSet</span></div>
          <p class="field-help">Freezes module registration after a health check. Margins and authority stay tunable.</p>
          <label class="checkbox-label"><input name="confirm" type="checkbox" required bind:checked={finalizeForm.confirm} /> I understand this cannot be undone.</label>
          <Button variant="filled" type="submit" disabled={!canWrite || busyForm === "finalize-form"}>Finalize module set</Button>
        </form>
      </div>
    </section>

    <section class="activity-panel" aria-labelledby="activity-heading">
      <div class="section-heading compact-heading">
        <div>
          <p class="eyebrow">Session log</p>
          <h2 id="activity-heading">Recent activity</h2>
        </div>
        <button class="text-button" id="clear-activity" type="button" onclick={clearActivity}>Clear</button>
      </div>
      <ol class="activity-list" id="activity-list">
        {#if activity.length === 0}
          <li class="empty-activity">{activityEmpty}</li>
        {:else}
          {#each activity as entry, index (index + entry.message + String(entry.time))}
            <li class="activity-item activity-{entry.kind}">
              <time dateTime={entry.time}>{entry.time}</time>
              <span>{entry.message}</span>
            </li>
          {/each}
        {/if}
      </ol>
    </section>
  </main>

  <datalist id="chain-options">
    {#each SUPPORTED_CHAINS as chain (chain.id)}
      <option value={String(chain.id)} label={chain.name}></option>
    {/each}
  </datalist>

  <footer class="site-footer">
    <span>Svelte 5 · m3-svelte · viem</span>
    <span>Same address on every configured deployment network.</span>
  </footer>
</div>
