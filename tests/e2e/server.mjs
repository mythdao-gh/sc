import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";
import { AbiCoder, Interface, JsonRpcProvider, ParamType, Wallet } from "ethers";
const encodeAbiParameters = (types, values) => AbiCoder.defaultAbiCoder().encode(types.map((t) => (typeof t === "string" ? t : ParamType.from(t))), values);
const encodeFunctionData = (o) => {
  const iface = new Interface(o.abi);
  // resolve overloads by argument count (viem's implicit behavior)
  const frags = iface.fragments.filter((f) => f.type === "function" && f.name === o.functionName);
  const frag = frags.length === 1 ? frags[0] : frags.find((f) => f.inputs.length === (o.args ?? []).length);
  if (!frag) throw new Error(`no overload of ${o.functionName} takes ${(o.args ?? []).length} args`);
  return iface.encodeFunctionData(frag, o.args ?? []);
};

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

function loadArtifact(fileName, contractName = fileName) {
  return JSON.parse(readFileSync(path.join(root, `out/${fileName}.sol/${contractName}.json`), "utf8"));
}

/** Safe lib artifacts live in the dedicated `safe` profile build (out-safe). */
function loadSafeArtifact(contractName) {
  execFileSync("forge", ["build", "--profile", "safe"], { cwd: root, stdio: "inherit" });
  return JSON.parse(readFileSync(path.join(root, `out-safe/${contractName}.sol/${contractName}.json`), "utf8"));
}

/** Deploys the SafeProxyFactory + singleton + fallback handler for the panel's creation flow. */
async function deploySafeInfra(walletClient, publicClient) {
  const fallbackHandler = await deployArtifact(walletClient, publicClient, loadSafeArtifact("CompatibilityFallbackHandler"));
  const singleton = await deployArtifact(walletClient, publicClient, loadSafeArtifact("Safe"));
  const factory = await deployArtifact(walletClient, publicClient, loadSafeArtifact("SafeProxyFactory"));
  return { factory, singleton, fallbackHandler };
}

async function deployArtifact(walletClient, publicClient, artifact, args = []) {
  const hash = await walletClient.deployContract({ abi: artifact.abi, bytecode: artifact.bytecode.object, args });
  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  if (!receipt.contractAddress) throw new Error("Anvil deployment did not return a contract address");
  return receipt.contractAddress;
}

async function sendAndWait(walletClient, publicClient, call) {
  const hash = await walletClient.writeContract(call);
  await publicClient.waitForTransactionReceipt({ hash });
}

async function deployModularProfile(walletClient, publicClient, account) {
  const weth = await deployArtifact(walletClient, publicClient, loadArtifact("MockWETH"));
  const authority = await deployArtifact(
    walletClient, publicClient, loadArtifact("OwnedAuthority"),
  );
  // Primed forwarder, mirroring the production deploy scripts: the proxy is primed
  // with the chain/user configuration and CREATEs the implementation itself.
  const proxyArtifact = loadArtifact("PrimedForwarder");
  const core = await deployArtifact(walletClient, publicClient, proxyArtifact, [account.address]);
  const coreArtifact = loadArtifact("ModularTokenCore");
  await sendAndWait(walletClient, publicClient, {
    address: core,
    abi: proxyArtifact.abi,
    functionName: "prime",
    args: [
      coreArtifact.bytecode.object,
      encodeAbiParameters(
        [
          { type: "address" }, { type: "bytes" }, { type: "address" },
          { type: "string" }, { type: "string" }, { type: "address" },
        ],
        [authority, encodeAbiParameters([{ type: "address" }], [account.address]), account.address, "Token", "TKN", weth],
      ),
    ],
  });
  const bridge = await deployArtifact(
    walletClient, publicClient, loadArtifact("ERC7786BridgeModule"), [account.address, []],
  );
  const nullAuthority = await deployArtifact(
    walletClient, publicClient, loadArtifact("NullAuthority"),
  );
  const bridgeArtifact = loadArtifact("ERC7786BridgeModule");

  // Bridge capability + a mock gateway link for cross-chain routing tests.
  await sendAndWait(walletClient, publicClient, {
    address: core, abi: coreArtifact.abi, functionName: "registerModule", args: [bridge, 2n],
  });
  const gateway = await deployArtifact(walletClient, publicClient, loadArtifact("MockGateway"));
  await sendAndWait(walletClient, publicClient, {
    address: bridge, abi: bridgeArtifact.abi, functionName: "addChain", args: [gateway, 2n],
  });

  // ERC-4626 reserve position for the managed-asset withdrawal path.
  const underlying = await deployArtifact(walletClient, publicClient, loadArtifact("MockUnderlying"));
  const vault = await deployArtifact(walletClient, publicClient, loadArtifact("MockERC4626Vault"), [underlying]);
  // Per-asset shared position module: the vault binding is immutable at construction.
  const position = await deployArtifact(
    walletClient, publicClient, loadArtifact("ERC4626PositionModule"), [underlying, vault],
  );
  await sendAndWait(walletClient, publicClient, {
    address: core, abi: coreArtifact.abi, functionName: "registerPositionModule", args: [underlying, position],
  });
  await sendAndWait(walletClient, publicClient, {
    address: core, abi: coreArtifact.abi, functionName: "addMargin", args: [underlying, 3n],
  });

  // Seed idle reserves at the IMPLEMENTATION (the forwarder proxy holds no funds),
  // then move half into the vault.
  const underlyingArtifact = loadArtifact("MockUnderlying");
  const coreImpl = await publicClient.readContract({
    address: core, abi: proxyArtifact.abi, functionName: "implementation",
  });
  await sendAndWait(walletClient, publicClient, {
    address: underlying, abi: underlyingArtifact.abi, functionName: "mint",
    args: [coreImpl, 10000000000000000000n],
  });
  await sendAndWait(walletClient, publicClient, {
    address: core, abi: coreArtifact.abi, functionName: "allocate", args: [underlying, 5000000000000000000n],
  });

  return { core, authority, nullAuthority, bridge, gateway, underlying, vault, position };
}

async function deployToken() {
  execFileSync("forge", ["build"], { cwd: root, stdio: "inherit" });
  const artifact = loadArtifact("Token");
  const provider = new JsonRpcProvider(rpcUrl, 31337);
  const account = new Wallet(anvilPrivateKey, provider);
  const publicClient = provider;
  const walletClient = account;
  const weth = await deployArtifact(walletClient, publicClient, loadArtifact("MockWETH"));
  // Primed forwarder, mirroring script/Deploy.s.sol.
  const proxyArtifact = loadArtifact("PrimedForwarder");
  const address = await deployArtifact(walletClient, publicClient, proxyArtifact, [account.address]);
  await sendAndWait(walletClient, publicClient, {
    address,
    abi: proxyArtifact.abi,
    functionName: "prime",
    args: [
      artifact.bytecode.object,
      encodeAbiParameters(
        [{ type: "address" }, { type: "string" }, { type: "string" }, { type: "address" }],
        [account.address, "Token", "TKN", weth],
      ),
    ],
  });

  // Wire a mock Axelar adapter + gas service so the UI's cross-chain + gas flow is testable.
  const adapter = await deployArtifact(walletClient, publicClient, loadArtifact("MockAxelar", "MockAxelarAdapter"));
  const gasService = await deployArtifact(walletClient, publicClient, loadArtifact("MockAxelar", "MockGasService"));
  const linkHash = await walletClient.writeContract({
    address,
    abi: artifact.abi,
    functionName: "addChain",
    args: [adapter, 2n],
  });
  await publicClient.waitForTransactionReceipt({ hash: linkHash });

  const modular = await deployModularProfile(walletClient, publicClient, account);
  const safe = await deploySafeInfra(walletClient, publicClient);

  mkdirSync(path.join(root, "tests/.e2e"), { recursive: true });
  writeFileSync(
    path.join(root, "tests/.e2e/deployment.json"),
    JSON.stringify({ address, owner: account.address, adapter, gasService, modular, safe }, null, 2),
  );
  return { address, gasService };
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
  const { address, gasService } = await deployToken();
  viteProcess = spawn("npm", ["run", "dev", "--", "--host", "127.0.0.1"], {
    cwd: root,
    env: {
      ...process.env,
      VITE_TOKEN_ADDRESS: address,
      VITE_GAS_SERVICE_ADDRESS: gasService,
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
