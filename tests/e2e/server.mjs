import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";
import { createPublicClient, createWalletClient, http } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { anvil } from "viem/chains";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const rpcUrl = "http://127.0.0.1:8545";
const viteUrl = "http://127.0.0.1:5173";
const anvilPrivateKey = "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80";

function sleep(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}

async function waitForAnvil() {
  for (let attempt = 0; attempt < 60; attempt += 1) {
    try {
      const response = await fetch(rpcUrl, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_chainId", params: [] }),
      });
      if (response.ok) return;
    } catch {
      // Anvil is still starting.
    }
    await sleep(250);
  }
  throw new Error("Anvil did not start on http://127.0.0.1:8545");
}

async function deployToken() {
  execFileSync("forge", ["build"], { cwd: root, stdio: "inherit" });
  const artifact = JSON.parse(readFileSync(path.join(root, "out/Token.sol/Token.json"), "utf8"));
  const account = privateKeyToAccount(anvilPrivateKey);
  const publicClient = createPublicClient({ chain: anvil, transport: http(rpcUrl) });
  const walletClient = createWalletClient({ account, chain: anvil, transport: http(rpcUrl) });
  const hash = await walletClient.deployContract({
    abi: artifact.abi,
    bytecode: artifact.bytecode.object,
    args: [account.address, "GoatCoin", "GOAT"],
  });
  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  if (!receipt.contractAddress) throw new Error("Anvil deployment did not return a contract address");

  mkdirSync(path.join(root, "tests/.e2e"), { recursive: true });
  writeFileSync(
    path.join(root, "tests/.e2e/deployment.json"),
    JSON.stringify({ address: receipt.contractAddress, owner: account.address }, null, 2),
  );
  return receipt.contractAddress;
}

const anvilProcess = spawn("anvil", ["--host", "127.0.0.1", "--port", "8545", "--chain-id", "31337", "--accounts", "10", "--silent"], {
  cwd: root,
  stdio: "ignore",
});
let viteProcess;
let shuttingDown = false;

async function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;
  viteProcess?.kill(signal);
  anvilProcess.kill(signal);
}

for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) {
  process.on(signal, () => void shutdown(signal));
}

try {
  await waitForAnvil();
  const address = await deployToken();
  viteProcess = spawn("npm", ["run", "dev", "--", "--host", "127.0.0.1"], {
    cwd: root,
    env: {
      ...process.env,
      VITE_TOKEN_ADDRESS: address,
      VITE_CHAIN_IDS: "31337",
      VITE_DEFAULT_CHAIN_ID: "31337",
      VITE_RPC_URL_ANVIL: rpcUrl,
    },
    stdio: "inherit",
  });
  viteProcess.on("exit", (code, signal) => {
    if (!shuttingDown) {
      anvilProcess.kill("SIGTERM");
      process.exit(code ?? (signal ? 1 : 0));
    }
  });
  await new Promise((resolve) => viteProcess.once("exit", resolve));
} finally {
  await shutdown("SIGTERM");
}
