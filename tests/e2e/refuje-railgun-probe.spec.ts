import { expect, test, type Page } from "@playwright/test";

/**
 * refuje private-deployment probe (T-2.4): the panel's RAILGUN mode with a
 * mocked funding source (the real zk engine is exercised by contract-api's
 * unit tests and needs proving artifacts). Asserts the privacy property
 * end-to-end on Anvil: the connected wallet funds an ephemeral deployer, the
 * proxy is deployed FROM the ephemeral (never the wallet), is a real
 * ERC1967Proxy whose owner() is the requested owner, and the dust is swept.
 */
const RPC = "http://127.0.0.1:8545";
const OWNER = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"; // anvil #0
const RECIPIENT = "0x70997970C51812dc3A010C7d01b50e0d17dc79C8"; // anvil #1
const IMPL_SLOT = "0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc";
const OWNER_FUNCTION = "0x8da5cb5b"; // owner()

interface RpcResponse {
  result?: string;
  error?: { message: string };
}

async function rpc(method: string, params: unknown[]): Promise<unknown> {
  const response = await fetch(RPC, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: Date.now(), method, params }),
  });
  const body = (await response.json()) as RpcResponse;
  if (body.error) throw new Error(`${method} failed: ${body.error.message}`);
  return body.result;
}

async function ethCall(to: string, data: string): Promise<string> {
  return (await rpc("eth_call", [{ to, data }, "latest"])) as string;
}

test("refuje RAILGUN mode: ephemeral deployer, real proxy, requested owner", async ({ page }) => {
  const panelUrl = process.env.PANEL_URL;
  if (!panelUrl) throw new Error("PANEL_URL is required");
  page.on("pageerror", (e) => console.log("[console pageerror]", e.message.slice(0, 200)));
  page.on("console", (m) => { if (m.type() === "error") console.log("[console err]", m.text().slice(0, 160)); });
  await installShims(page);
  await page.goto(panelUrl);

  await page.selectOption("#wallet-select", { label: "Anvil Owner Wallet" });
  await page.click("#connect-wallet");
  await expect(page.locator("#account-output")).toHaveText(OWNER);

  // The ephemeral RPC for the funded deployer.
  await page.fill("#rpc-url", RPC);
  await page.fill("#deploy-owner", RECIPIENT);
  await page.selectOption("#deploy-execution-mode", "railgun");
  await page.click("#deploy-refuje");

  await expect(page.locator("#instance-status")).toContainText("Private deployment complete", {
    timeout: 45_000,
  });

  const proxy = (await page.locator("#instance-address").inputValue()).trim();
  expect(proxy).toMatch(/^0x[0-9a-fA-F]{40}$/);

  // 1. The funded identity was a fresh ephemeral, never the connected wallet.
  const funded = await page.evaluate(() => window.__fundedEphemeral);
  expect(funded.length).toBeGreaterThanOrEqual(1);
  expect(funded[0].toLowerCase()).not.toBe(OWNER.toLowerCase());

  // 2. The deployed contract is a tiny proxy (not a bare 11KB Refuje impl).
  const code = (await rpc("eth_getCode", [proxy, "latest"])) as string;
  expect(code.length).toBeGreaterThan(2);
  expect(code.length).toBeLessThan(300); // ERC1967Proxy runtime is ~100 bytes; the Refuje impl is ~11KB

  // 3. The proxy's owner is the requested owner (initialize ran with the arg).
  const owner = await ethCall(proxy, OWNER_FUNCTION);
  expect(owner.toLowerCase()).toContain(RECIPIENT.slice(2).toLowerCase());

  // 4. The ERC-1967 implementation slot points at a live contract.
  const implSlot = (await rpc("eth_getStorageAt", [proxy, IMPL_SLOT, "latest"])) as string;
  const impl = "0x" + implSlot.slice(-40);
  expect(parseInt(impl, 16)).not.toBe(0);
  const implCode = (await rpc("eth_getCode", [impl, "latest"])) as string;
  expect(implCode.length).toBeGreaterThan(2);

  // 5. The sweep moved the dust off the ephemeral (only the reserve remains).
  const ephemeralBalance = BigInt((await rpc("eth_getBalance", [funded[0], "latest"])) as string);
  expect(ephemeralBalance).toBeLessThanOrEqual(1_100_000_000_000_000n); // ~0.0011 native reserve

  await page.close();
});

declare global {
  interface Window {
    __fundedEphemeral: string[];
  }
}

async function installShims(page: Page): Promise<void> {
  await page.addInitScript(
    ({ endpoint, ownerAddress }) => {
      const listeners = new Map<string, Set<(...args: unknown[]) => void>>();
      const emit = (event: string, ...args: unknown[]) => {
        for (const listener of listeners.get(event) ?? []) listener(...args);
      };
      const provider = {
        async request({ method, params = [] }: { method: string; params?: unknown[] }) {
          if (method === "eth_requestAccounts" || method === "eth_accounts") {
            emit("accountsChanged", [ownerAddress]);
            return [ownerAddress];
          }
          if (method === "eth_chainId") return "0x7a69";
          if (method === "wallet_switchEthereumChain" || method === "wallet_addEthereumChain") return null;
          const response = await fetch(endpoint, {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({ jsonrpc: "2.0", id: Date.now(), method, params }),
          });
          const body = await response.json();
          if (body.error) throw new Error(body.error.message ?? "RPC failed");
          return body.result;
        },
        on(event: string, listener: (...args: unknown[]) => void) {
          const set = listeners.get(event) ?? new Set();
          set.add(listener);
          listeners.set(event, set);
        },
        removeListener(event: string, listener: (...args: unknown[]) => void) {
          listeners.get(event)?.delete(listener);
        },
      };

      const detail = { info: { uuid: "anvil-owner", name: "Anvil Owner Wallet", icon: "", rdns: "com.example.anvil" }, provider };
      window.addEventListener("eip6963:requestProvider", () => {
        window.dispatchEvent(new CustomEvent("eip6963:announceProvider", { detail }));
      });

      // Exposed for the funding mock: the owner's provider can move funds.
      (window as unknown as { __anvilOwnerProvider: unknown }).__anvilOwnerProvider = provider;

      // Mock funding source: really funds the ephemeral deployer from the
      // owner's account (the real RAILGUN unshield stands in here).
      const funded: string[] = [];
      (window as unknown as { __fundedEphemeral: string[] }).__fundedEphemeral = funded;
      (window as unknown as { __contractApiFunding: unknown }).__contractApiFunding = async () => ({
        // eslint-disable-next-line @typescript-eslint/no-unused-vars
        async *fund(to: string, amount: bigint) {
          funded.push(to);
          yield { phase: "prepared" };
          const response = await fetch(endpoint, {
            method: "POST",
            headers: { "content-type": "application/json" },
            body: JSON.stringify({
              jsonrpc: "2.0",
              id: Date.now(),
              method: "eth_sendTransaction",
              params: [{ from: ownerAddress, to, value: "0x" + amount.toString(16) }],
            }),
          });
          const body = await response.json();
          if (body.error) throw new Error(body.error.message);
          yield { phase: "submitted", txHash: body.result };
          yield { phase: "confirmed", txHash: body.result };
        },
        async buildNativeShield(amount: bigint) {
          // Sweep target stands in for the RAILGUN shield transaction.
          return { to: "0x000000000000000000000000000000000000dEaD", data: "0x", value: amount };
        },
      });
    },
    { endpoint: RPC, ownerAddress: OWNER },
  );
  page.on("dialog", (dialog) => void dialog.accept());
}
