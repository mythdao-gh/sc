import { readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { expect, test, type Page } from "@playwright/test";
import { FunctionFragment } from "ethers";
const toFunctionSelector = (sig) => FunctionFragment.getSelector(typeof sig === "string" ? sig : `${sig.name}(${sig.inputs.map((i) => i.type).join(",")})`);

const rpcUrl = "http://127.0.0.1:8545";
const here = path.dirname(fileURLToPath(import.meta.url));

const IMPLEMENTATION_SELECTOR = toFunctionSelector("function implementation() view returns (address)");

/** Reads the implementation a bootstrap proxy delegates to. */
async function proxyImplementation(proxyAddress: string): Promise<string> {
  const response = await fetch(rpcUrl, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_call", params: [{ to: proxyAddress, data: IMPLEMENTATION_SELECTOR }, "latest"] }),
  });
  const body = await response.json() as { result?: string };
  if (!body.result || body.result.length < 66) throw new Error("implementation() call failed");
  return `0x${body.result.slice(-40)}`;
}

type Deployment = {
  address: string;
  owner: string;
  adapter: string;
  gasService: string;
  modular: {
    core: string;
    authority: string;
    nullAuthority: string;
    bridge: string;
    gateway: string;
    underlying: string;
    vault: string;
    position: string;
  };
};

/** The webServer (tests/e2e/server.mjs) writes this after deploying; read lazily per test. */
function loadDeployment(): Deployment {
  return JSON.parse(readFileSync(path.resolve(here, "../.e2e/deployment.json"), "utf8")) as Deployment;
}
const owner = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";
const recipient = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8";

async function installEip6963Wallets(page: Page): Promise<void> {
  await page.addInitScript(({ endpoint, ownerAddress, recipientAddress }) => {
    function makeProvider(account: string, name: string, uuid: string, initiallyConnected: boolean) {
      let accounts = initiallyConnected ? [account] : [];
      let chainId = "0x7a69";
      const listeners = new Map<string, Set<(...args: unknown[]) => void>>();

      const emit = (event: string, ...args: unknown[]) => {
        for (const listener of listeners.get(event) ?? []) listener(...args);
      };

      const provider = {
        async request({ method, params = [] }: { method: string; params?: unknown[] }) {
          if (method === "eth_requestAccounts") {
            accounts = [account];
            emit("accountsChanged", accounts);
            return accounts;
          }
          if (method === "eth_accounts") return accounts;
          if (method === "eth_chainId") return chainId;
          if (method === "wallet_switchEthereumChain") {
            chainId = (params[0] as { chainId: string }).chainId;
            emit("chainChanged", chainId);
            return null;
          }
          if (method === "wallet_addEthereumChain") return null;

          const response = await fetch(endpoint, {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({ jsonrpc: "2.0", id: Date.now(), method, params }),
          });
          const body = await response.json();
          if (body.error) {
            console.error(`RPC-FAIL ${method} ${JSON.stringify(params).slice(0, 240)} :: ${body.error.message}`);
            const error = new Error(body.error.message ?? "RPC request failed") as Error & { code?: number };
            error.code = body.error.code;
            throw error;
          }
          return body.result;
        },
        on(event: string, listener: (...args: unknown[]) => void) {
          const listenersForEvent = listeners.get(event) ?? new Set();
          listenersForEvent.add(listener);
          listeners.set(event, listenersForEvent);
        },
        removeListener(event: string, listener: (...args: unknown[]) => void) {
          listeners.get(event)?.delete(listener);
        },
      };

      return { provider, info: { uuid, name, rdns: `com.example.${uuid}` } };
    }

    const wallets = [
      makeProvider(ownerAddress, "Anvil Owner Wallet", "anvil-owner", false),
      makeProvider(recipientAddress, "Anvil Viewer Wallet", "anvil-viewer", false),
    ];
    // Exposed for the private-deployment funding hook.
    (window as unknown as { __anvilOwnerProvider: unknown }).__anvilOwnerProvider = wallets[0].provider;

    window.addEventListener("eip6963:requestProvider", () => {
      for (const wallet of wallets) {
        window.dispatchEvent(new CustomEvent("eip6963:announceProvider", { detail: wallet }));
      }
    });
  }, { endpoint: rpcUrl, ownerAddress: owner, recipientAddress: recipient });
}

test("discovers EIP-6963 wallets, connects, reads, and gates owner controls", async ({ page }) => {
  await installEip6963Wallets(page);
  await page.goto("/");

  await expect(page.locator("#wallet-select option")).toHaveCount(3);
  await expect(page.locator("#wallet-select")).toContainText("Anvil Owner Wallet");
  await expect(page.locator("#wallet-select")).toContainText("Anvil Viewer Wallet");

  await page.getByRole("button", { name: "Connect wallet" }).click();
  await expect(page.locator("#token-name")).toHaveText("Token");
  await expect(page.locator("#network-pill")).toHaveText("Anvil");
  await expect(page.locator("#owner-panel")).toBeVisible();
  await expect(page.locator("#add-chain-form")).toBeVisible();

  await page.locator("#wallet-select").selectOption("anvil-viewer");
  await page.getByRole("button", { name: "Connect wallet" }).click();
  await expect(page.locator("#owner-panel")).toBeHidden();
  await expect(page.locator("#owner-status")).toHaveText("Connected wallet is not the owner · EOA");
});

test("executes a token transfer against Anvil", async ({ page }) => {
  await installEip6963Wallets(page);
  await page.goto("/");
  await page.getByRole("button", { name: "Connect wallet" }).click();
  await expect(page.locator("#owner-panel")).toBeVisible();

  // Keep most of the supply on the owner for the later cross-chain tests.
  await page.locator("#transfer-form input[name=to]").fill(recipient);
  await page.locator("#transfer-form input[name=amount]").fill("0.1");
  await page.locator("#transfer-form button[type=submit]").click();
  await expect(page.locator("#status-notice")).toHaveText("Transfer confirmed.", { timeout: 30_000 });

  await page.locator("#balance-form input[name=account]").fill(recipient);
  await page.locator("#balance-form button[type=submit]").click();
  await expect(page.locator("#balance-result")).toContainText("0.1 TKN");
});

test("cross-chain transfer prepays Axelar destination gas", async ({ page }) => {
  await installEip6963Wallets(page);
  await page.goto("/");
  await page.getByRole("button", { name: "Connect wallet" }).click();
  await expect(page.locator("#owner-panel")).toBeVisible();

  await page.locator("#crosschain-form input[name=destChain]").fill("2");
  await page.locator("#crosschain-form input[name=to]").fill(recipient);
  await page.locator("#crosschain-form input[name=amount]").fill("0.5");
  await page.locator("#crosschain-form input[name=gasAmount]").fill("0.0001");
  await page.locator("#crosschain-form button[type=submit]").click();

  await expect(page.locator("#status-notice")).toHaveText("Destination gas payment confirmed.", { timeout: 60_000 });

  // The mock gas service must have received the payment with the adapter as sender.
  const { gasService, adapter } = loadDeployment();
  const response = await fetch(rpcUrl, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      jsonrpc: "2.0",
      id: 1,
      method: "eth_getLogs",
      params: [{ address: gasService }],
    }),
  });
  const body = await response.json();
  expect(body.result.length).toBeGreaterThan(0);
  // topics[1] is the indexed sender: the link adapter, not the user.
  expect(body.result[0].topics[1].toLowerCase()).toContain(adapter.slice(2).toLowerCase());
});

test("cross-chain transfer without gas prepayment skips the gas call", async ({ page }) => {
  await installEip6963Wallets(page);
  await page.goto("/");
  await page.getByRole("button", { name: "Connect wallet" }).click();
  await expect(page.locator("#owner-panel")).toBeVisible();

  await page.locator("#crosschain-form input[name=destChain]").fill("2");
  await page.locator("#crosschain-form input[name=to]").fill(recipient);
  await page.locator("#crosschain-form input[name=amount]").fill("0.1");
  await page.locator("#crosschain-form input[name=payGas]").uncheck();
  await expect(page.locator("#crosschain-form input[name=gasAmount]")).toBeDisabled();
  await page.locator("#crosschain-form button[type=submit]").click();

  await expect(page.locator("#status-notice")).toHaveText("Cross-chain transfer confirmed.", { timeout: 30_000 });
});

async function gotoModularDashboard(page: Page): Promise<void> {
  const { modular } = loadDeployment();
  await page.addInitScript((core) => {
    sessionStorage.setItem("modular-token.session-deployment.31337", core);
  }, modular.core);
  await page.goto("/");
}

test("modular dashboard shows authority status and authority-gated admin", async ({ page }) => {
  await installEip6963Wallets(page);
  await gotoModularDashboard(page);
  await page.getByRole("button", { name: "Connect wallet" }).click();

  await expect(page.locator("#token-name")).toHaveText("Token");
  await expect(page.locator("#owner-label")).toHaveText("Authority module");
  await expect(page.locator("#owner-status")).toContainText("owned by");
  await expect(page.locator("#owner-status")).toContainText("bridge");
  await expect(page.locator("#owner-panel")).toBeVisible();
  await expect(page.locator("#set-authority-form")).toBeVisible();
  await expect(page.locator("#finalize-form")).toBeVisible();
  await expect(page.locator("#transfer-owner-form")).toBeHidden();
  await expect(page.locator("#renounce-form")).toBeHidden();

  await page.locator("#wallet-select").selectOption("anvil-viewer");
  await page.getByRole("button", { name: "Connect wallet" }).click();
  await expect(page.locator("#owner-panel")).toBeHidden();
  await expect(page.locator("#owner-status")).toHaveText("Connected wallet is not authorized by the authority module · EOA");
});

test("modular cross-chain transfer routes through the bridge module", async ({ page }) => {
  await installEip6963Wallets(page);
  await gotoModularDashboard(page);
  await page.getByRole("button", { name: "Connect wallet" }).click();
  await expect(page.locator("#owner-panel")).toBeVisible();

  await page.locator("#crosschain-form input[name=destChain]").fill("2");
  await page.locator("#crosschain-form input[name=to]").fill(recipient);
  await page.locator("#crosschain-form input[name=amount]").fill("0.1");
  await page.locator("#crosschain-form input[name=payGas]").uncheck();
  await page.locator("#crosschain-form button[type=submit]").click();
  await expect(page.locator("#status-notice")).toHaveText("Cross-chain transfer confirmed.", { timeout: 30_000 });
});

test("modular withdrawal sources vault liquidity through the position module", async ({ page }) => {
  await installEip6963Wallets(page);
  await gotoModularDashboard(page);
  await page.getByRole("button", { name: "Connect wallet" }).click();
  await expect(page.locator("#owner-panel")).toBeVisible();

  const { modular } = loadDeployment();
  await page.locator("#withdraw-form input[name=token]").fill(modular.underlying);
  await page.locator("#withdraw-form input[name=amount]").fill("1");
  await page.locator("#withdraw-form input[name=target]").fill(recipient);
  await page.locator("#withdraw-form button[type=submit]").click();
  await expect(page.locator("#status-notice")).toHaveText("Withdraw confirmed.", { timeout: 30_000 });
});

test("modular renounce flips the dashboard to permissionless", async ({ page }) => {
  await installEip6963Wallets(page);
  await gotoModularDashboard(page);
  await page.getByRole("button", { name: "Connect wallet" }).click();
  await expect(page.locator("#owner-panel")).toBeVisible();

  const { modular } = loadDeployment();
  await page.locator("#set-authority-form input[name=next]").fill(modular.nullAuthority);
  await page.locator("#set-authority-form button[type=submit]").click();
  await expect(page.locator("#status-notice")).toHaveText("Set authority confirmed.", { timeout: 30_000 });

  await expect(page.locator("#owner-panel")).toBeHidden();
  await expect(page.locator("#owner-status")).toHaveText("Permissionless: null authority");
});

test("deploys a minimal modular profile from the browser wallet", async ({ page }) => {
  await installEip6963Wallets(page);
  await page.goto("/");
  await page.getByRole("button", { name: "Connect wallet" }).click();

  await page.locator("#deploy-form select[name=topology]").selectOption("modular");
  await page.locator("#deploy-form input[name=name]").fill("Modular Test");
  await page.locator("#deploy-form input[name=symbol]").fill("MOD");
  await page.locator("#deploy-form button[type=submit]").click();
  await expect(page.locator("#status-notice")).toHaveText("Modular core deployment confirmed.", { timeout: 60_000 });

  const result = await page.locator("#deploy-result").textContent();
  const match = result?.match(/Address: (0x[a-fA-F0-9]{40})/);
  expect(match).not.toBeNull();
  const deployedAddress = match?.[1];
  if (!deployedAddress) throw new Error("The deploy result did not contain an address.");

  // The user-facing address hosts the bootstrap proxy (its runtime code embeds the
  // immutable bootstrapper, so it differs per deployer). Bytecode parity is checked on
  // the implementation the proxy delegates to.
  const artifact = JSON.parse(
    readFileSync(path.resolve(here, "../../out/ModularTokenCore.sol/ModularTokenCore.json"), "utf8"),
  ) as { deployedBytecode: { object: string } };
  const implAddress = await proxyImplementation(deployedAddress);
  const response = await fetch(rpcUrl, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_getCode", params: [implAddress, "latest"] }),
  });
  const body = await response.json() as { result?: string };
  // The impl runtime embeds its immutable trusted forwarder (the proxy); normalize it
  // out before comparing against the artifact's zero-address placeholder.
  const normalized = body.result?.toLowerCase().split(deployedAddress.slice(2).toLowerCase()).join("0".repeat(40));
  expect(normalized).toBe(artifact.deployedBytecode.object.toLowerCase());

  await page.locator("#use-deployment-button").click();
  await expect(page.locator("#token-name")).toHaveText("Modular Test");
  await expect(page.locator("#owner-label")).toHaveText("Authority module");
});

test("deploys from the browser wallet with Forge-identical bytecode", async ({ page }) => {
  await installEip6963Wallets(page);
  await page.goto("/?salt=copy-salt&name=Copy%20Token&symbol=COPY");
  await expect(page.locator("#deploy-form input[name=salt]")).toHaveValue("copy-salt");
  await expect(page.locator("#deploy-form input[name=name]")).toHaveValue("Copy Token");
  await expect(page.locator("#deploy-form input[name=symbol]")).toHaveValue("COPY");
  await page.getByRole("button", { name: "Connect wallet" }).click();
  await expect(page.locator("#deploy-form button[type=submit]")).toBeEnabled();

  await page.locator("#deploy-form button[type=submit]").click();
  await expect(page.locator("#status-notice")).toHaveText("Token deployment confirmed.", { timeout: 30_000 });

  const result = await page.locator("#deploy-result").textContent();
  const match = result?.match(/Address: (0x[a-fA-F0-9]{40})/);
  expect(match).not.toBeNull();
  const deployedAddress = match?.[1];
  if (!deployedAddress) throw new Error("The deploy result did not contain an address.");

  const artifact = JSON.parse(readFileSync(path.resolve(here, "../../out/Token.sol/Token.json"), "utf8")) as {
    deployedBytecode: { object: string };
  };
  async function rpc(method: string, params: unknown[]): Promise<string> {
    const response = await fetch(rpcUrl, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: Date.now(), method, params }),
    });
    const body = await response.json() as { result?: string; error?: { message?: string } };
    if (body.error) throw new Error(body.error.message ?? "RPC request failed");
    return body.result ?? "";
  }

  // Compare implementation bytecode. The impl runtime embeds its immutable trusted
  // forwarder address, so normalize it out of both sides before comparing (the
  // forge artifact carries the zero-address placeholder).
  const browserImpl = await proxyImplementation(deployedAddress);
  const forgeImpl = await proxyImplementation(loadDeployment().address);
  const browserCode = (await rpc("eth_getCode", [browserImpl, "latest"])).toLowerCase();
  const forgeCode = (await rpc("eth_getCode", [forgeImpl, "latest"])).toLowerCase();
  const artifactCode = artifact.deployedBytecode.object.toLowerCase();
  const stripForwarder = (code: string, forwarder: string) =>
    code.split(forwarder.slice(2).toLowerCase()).join("0".repeat(40));
  const normalizedBrowser = stripForwarder(browserCode, deployedAddress);
  const normalizedForge = stripForwarder(forgeCode, loadDeployment().address);
  expect(normalizedBrowser).toBe(artifactCode);
  expect(normalizedBrowser).toBe(normalizedForge);

  await page.locator("#use-deployment-button").click();
  await expect(page.locator("#contract-address")).toHaveText(deployedAddress);
  await expect(page.locator("#token-name")).toHaveText("Copy Token");
  await expect(page.locator("#token-symbol")).toHaveText("COPY");
});

test("deploys privately: RAILGUN-funded ephemeral deployer signs, not the connected wallet", async ({ page }) => {
  await installEip6963Wallets(page);
  await page.addInitScript((ownerAddress: string) => {
    const funded: string[] = [];
    const win = window as unknown as {
      __fundedAddresses: string[];
      __anvilOwnerProvider: { request: (args: { method: string; params?: unknown[] }) => Promise<string> };
      __contractApiFunding: () => Promise<unknown>;
    };
    win.__fundedAddresses = funded;
    // Mock funding source: stands in for the RAILGUN context, but really funds
    // the ephemeral deployer from the connected account so the deploy has gas.
    win.__contractApiFunding = async () => ({
      async *fund(to: string, amount: bigint) {
        funded.push(to);
        yield { phase: "prepared" };
        const hash = await win.__anvilOwnerProvider.request({
          method: "eth_sendTransaction",
          params: [{ from: ownerAddress, to, value: `0x${amount.toString(16)}` }],
        });
        yield { phase: "submitted", txHash: hash };
        yield { phase: "confirmed", txHash: hash };
      },
      async buildNativeShield(amount: bigint) {
        // Sweep target stands in for the RAILGUN shield transaction.
        return { to: "0x000000000000000000000000000000000000dEaD", data: "0x", value: amount };
      },
    });
  }, owner);
  await page.goto("/");
  await page.getByRole("button", { name: "Connect wallet" }).click();

  const modeSelect = page.locator("#deploy-execution-mode");
  await expect(modeSelect.locator("option[value=railgun]")).toBeEnabled();
  await modeSelect.selectOption("railgun");
  await page.locator("#deploy-form button[type=submit]").click();
  // The final status is the sweep's: fund -> deploy -> sweep all completed.
  await expect(page.locator("#status-notice")).toHaveText("RAILGUN sweep: confirmed", { timeout: 60_000 });

  const result = await page.locator("#deploy-result").textContent();
  const match = result?.match(/Address: (0x[a-fA-F0-9]{40})/);
  expect(match).not.toBeNull();
  const deployedAddress = match?.[1];
  if (!deployedAddress) throw new Error("The deploy result did not contain an address.");

  // The privacy property: the proxy's immutable deployer is the ephemeral EOA,
  // not the connected wallet — and it matches the address the funding hook funded.
  const response = await fetch(rpcUrl, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      jsonrpc: "2.0",
      id: 1,
      method: "eth_call",
      params: [{ to: deployedAddress, data: toFunctionSelector("function deployer() view returns (address)") }, "latest"],
    }),
  });
  const body = await response.json() as { result?: string };
  const deployerOf = `0x${body.result?.slice(-40) ?? ""}`;
  expect(deployerOf.toLowerCase()).not.toBe(owner.toLowerCase());
  const funded = await page.evaluate(() => (window as unknown as { __fundedAddresses: string[] }).__fundedAddresses);
  expect(funded.length).toBe(1);
  expect(funded[0].toLowerCase()).toBe(deployerOf.toLowerCase());
});

test("fully-private deploy builds the Relay Adapt batch with a one-time deployer key signature", async ({ page }) => {
  await installEip6963Wallets(page);
  await page.addInitScript(() => {
    const win = window as unknown as { __capturedBatch?: unknown[]; __contractApiExecutor?: unknown };
    // Relay Adapt stand-in: capture the batch and pretend it mined.
    win.__contractApiExecutor = async (calls: unknown[]) => {
      win.__capturedBatch = calls;
      return ["0x" + "ab".repeat(32)];
    };
  });
  await page.goto("/");
  await page.getByRole("button", { name: "Connect wallet" }).click();

  const modeSelect = page.locator("#deploy-execution-mode");
  await expect(modeSelect.locator("option[value=railgun-full]")).toBeEnabled();
  await modeSelect.selectOption("railgun-full");
  await page.locator("#deploy-form button[type=submit]").click();
  await expect(page.locator("#status-notice")).toHaveText("Token deployment confirmed (fully private).", { timeout: 30_000 });

  const result = await page.locator("#deploy-result").textContent();
  const match = result?.match(/Address: (0x[a-fA-F0-9]{40})/);
  expect(match).not.toBeNull();
  const proxyAddress = match![1];

  // The batch: [deployCreate2, prime(sig)]. The prime targets the precomputed
  // proxy and carries a signature from a one-time deployer key.
  const batch = await page.evaluate(() => (window as unknown as { __capturedBatch: { to: string; data: string }[] }).__capturedBatch);
  expect(batch.length).toBe(2);
  expect(batch[0].to).toBe("0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed"); // CreateX
  expect(batch[1].to.toLowerCase()).toBe(proxyAddress.toLowerCase());
  const { AbiCoder, Interface, keccak256, verifyMessage, getBytes } = await import("ethers");
  const { primedForwarderAbi } = await import("../../src/abi.ts");
  const decoded = new Interface(primedForwarderAbi as never).parseTransaction({ data: batch[1].data as `0x${string}` });
  const [creationCode, config, signature] = decoded!.args as unknown as [`0x${string}`, `0x${string}`, `0x${string}`];
  const payloadHash = keccak256(
    AbiCoder.defaultAbiCoder().encode(
      ["address", "bytes32", "bytes32"],
      [proxyAddress, keccak256(creationCode), keccak256(config)],
    ),
  );
  const deployer = verifyMessage(getBytes(payloadHash), signature);
  // The privacy property: the deployer key is fresh — not the connected wallet.
  expect(deployer.toLowerCase()).not.toBe(owner.toLowerCase());
});

test("creates a Safe from the panel and deploys with it as owner", async ({ page }) => {
  const { safe } = loadDeployment() as typeof loadDeployment extends () => infer T ? T & { safe: { factory: string; singleton: string; fallbackHandler: string } } : never;
  await installEip6963Wallets(page);
  await page.goto(
    `/?safefactory=${safe.factory}&safesingleton=${safe.singleton}&safefallback=${safe.fallbackHandler}`,
  );
  await page.getByRole("button", { name: "Connect wallet" }).click();

  const ownerInput = page.locator("#deploy-form input[name=owner]");
  const ownerStatus = page.locator("#deploy-owner-status");

  // A plain address classifies as an EOA.
  await ownerInput.fill(owner);
  await expect(ownerStatus).toHaveText("EOA — signs with a private key.");

  // Creating a Safe through the panel: connected account is the sole owner.
  await page.locator("#create-safe-box summary").click();
  await page.locator("#deploy-form textarea[name=safeOwners]").fill(owner);
  await page.locator("#deploy-form input[name=safeThreshold]").fill("1");
  await expect(page.locator("#safe-predicted")).toContainText("Predicted Safe address: 0x", { timeout: 20_000 });
  const predicted = await page.locator("#safe-predicted").textContent();

  await page.locator("#create-safe-button").click();
  await expect(ownerStatus).toHaveText(/Safe — 1 owner, threshold 1\./, { timeout: 30_000 });
  const safeAddress = await ownerInput.inputValue();
  expect(safeAddress).toMatch(/^0x[a-fA-F0-9]{40}$/);
  // The predicted address is the address that was actually deployed.
  expect(predicted).toContain(safeAddress);

  // The Safe exists on-chain and answers getOwners with the connected account.
  const OWNERS_SELECTOR = toFunctionSelector("function getOwners() view returns (address[])");
  const response = await fetch(rpcUrl, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_call", params: [{ to: safeAddress, data: OWNERS_SELECTOR }, "latest"] }),
  });
  const body = await response.json() as { result?: string };
  expect(body.result).toBeDefined();
  expect((body.result as string).toLowerCase()).toContain(owner.slice(2).toLowerCase());

  // Deploy with the Safe as owner (legacy topology), then verify owner() on-chain.
  await page.locator("#deploy-form button[type=submit]").click();
  await expect(page.locator("#status-notice")).toHaveText("Token deployment confirmed.", { timeout: 60_000 });
  const result = await page.locator("#deploy-result").textContent();
  const match = result?.match(/Address: (0x[a-fA-F0-9]{40})/);
  expect(match).not.toBeNull();
  const deployedAddress = match?.[1];
  if (!deployedAddress) throw new Error("The deploy result did not contain an address.");

  const OWNER_SELECTOR = toFunctionSelector("function owner() view returns (address)");
  const ownerResponse = await fetch(rpcUrl, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_call", params: [{ to: deployedAddress, data: OWNER_SELECTOR }, "latest"] }),
  });
  const ownerBody = await ownerResponse.json() as { result?: string };
  expect(ownerBody.result?.slice(-40).toLowerCase()).toBe(safeAddress.slice(2).toLowerCase());
});
