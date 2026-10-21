# Token contract + dashboard

This repository contains the `Token` smart contract and a small wallet-connected UI built with TypeScript, Vite, and vanilla HTML/CSS.

Everything here is generic, unbranded infrastructure: the contracts, deployment scripts, salts, and UI defaults use neutral names (`Token`/`TKN`) so anyone can clone, fork, and remake it. **GoatCoin** is the pilot deployment of this stack — the same code with `TOKEN_NAME=GoatCoin TOKEN_SYMBOL=GOAT` (browser: `?name=GoatCoin&symbol=GOAT&salt=goatcoin`) — demonstrating modular, permissionless, near-zero-cost token infrastructure in production.

## The pilot: GoatCoin

The defaults in this repo deploy a neutral demo token. The pilot deployment applies its own brand on top:

```sh
TOKEN_NAME=GoatCoin TOKEN_SYMBOL=GOAT ./deploy.sh <deployer address>
TOKEN_NAME=GoatCoin TOKEN_SYMBOL=GOAT PROFILE=full forge script script/DeployModular.s.sol --broadcast --rpc-url <rpc>
```

Token name, symbol, and salt are deployment parameters, not code: every project gets the same audited contracts, the same shared authority/bridge/adapter modules, and its own deterministic core address derived from its own parameters. Fork it, rename it, ship it.

## Smart contract

The Foundry project contains the contract in [`src/Token.sol`](src/Token.sol). Use the existing Foundry commands to build and test it:

```sh
forge build
forge test
```

The test suite covers the contract at several levels:

- **Unit/fuzz tests** ([`test/Token.t.sol`](test/Token.t.sol)) pin the deposit/withdrawal exchange-rate math, fee margins, and access control.
- **Invariant tests** ([`test/Token.invariant.t.sol`](test/Token.invariant.t.sol)) fuzz randomized call sequences over transfers, deposits, withdrawals, and cross-chain send/receive, asserting supply accounting and ownership stability.
- **Symbolic tests** ([`test/Token.symbolic.t.sol`](test/Token.symbolic.t.sol)) prove the exchange-rate and supply properties for all inputs with the built-in SMT engine (requires `z3`):

  ```sh
  forge test --symbolic
  ```

- **Fork tests** ([`test/Token.axelar.fork.t.sol`](test/Token.axelar.fork.t.sol), [`test/CreateX.fork.t.sol`](test/CreateX.fork.t.sol)) verify the cross-chain path end to end on a mainnet fork: the CreateX address math matches `deployCreate2` exactly, and `crosschainTransfer` routes a correctly-encoded message through the real Axelar gateway. They are skipped in CI (need mainnet RPC); run locally with `forge test --match-contract ".*ForkTest"`.
- **Mutation testing** measures how well the suite detects injected faults:

  ```sh
  forge test --mutate --mutate-contract Token
  ```

  Current score: 97.6% (120/123 mutants killed); the three surviving mutants are provably equivalent to the original code (`> 0` vs `!= 0` on unsigned integers, and a `>=` vs `>` comparison whose branches converge).

### Modular architecture (in progress)

A modular topology is being built alongside the monolith per [`plans/modular-token.md`](plans/modular-token.md). The minimal core ([`src/core/ModularTokenCore.sol`](src/core/ModularTokenCore.sol)) keeps ERC-20 accounting, reserve valuation, and capability-scoped module calls; passive reserves live behind the synchronous [`IPositionModule`](src/interfaces/IPositionModule.sol) seam.

The first position adapter is [`ERC4626PositionModule`](src/modules/ERC4626PositionModule.sol). It supports synchronous EIP-4626 vaults only: `preview`/`max` methods plan calls, but success is decided by measured balance and share deltas, so a vault whose withdrawal output is short or delayed reverts the whole core withdrawal atomically. Request-based (asynchronous) vaults are unsupported by design.

Authorization in the modular core is itself a module ([`IAuthorityModule`](src/interfaces/IAuthorityModule.sol)). Three modes share one seam:

- **Owned** — [`OwnedAuthority`](src/modules/OwnedAuthority.sol) authorizes one account, which may be an EOA or a multisig.
- **Governance** — any contract implementing `IAuthorityModule` (a timelock or governor) plugs in without core changes.
- **Permissionless** — [`NullAuthority`](src/modules/NullAuthority.sol) authorizes nothing. Bootstrap configures the module set, `finalizeModuleSet()` health-checks and freezes it, and pointing the core at the null authority is the irreversible renunciation handoff. User deposits/withdrawals and capability-scoped module operations keep working.

Cross-chain transport is a module too: [`ERC7786BridgeModule`](src/modules/ERC7786BridgeModule.sol) owns gateway links, ERC-7930 payloads, message authorization, and replay protection, and mints/burns only through the `MINT_BURN` capability.

All modules are multi-tenant: they carry no per-core binding, so one deployment serves many coins. The authority keeps an owner per core (claimed by the core at construction with arbitrary bootstrap data — `OwnedAuthority` decodes an owner, `RoleAuthority` decodes an admin plus operator set), the bridge dispatches per-core (sends name the core; receives carry it in the payload), and position modules are per-asset but shared: one `ERC4626PositionModule(asset, vault)` instance vaults that asset for every core, with yield socialized pro-rata in base-asset terms while a per-core share ledger keeps tenants isolated. A second project can deploy only its core and reuse the canonical authority, bridge, adapter, and position modules — see the "shared modules" column in the gas report.

**Transparent ETH support.** Both the legacy `Token` and `ModularTokenCore` hold a `weth` configuration: `depositEth` wraps native ETH to WETH and credits shares exactly like a WETH deposit, `withdrawEth` burns shares and returns native ETH, and plain ETH transfers to the contract auto-deposit. Users never touch WETH.

**Stable cross-chain addresses via primed forwarders.** The token/core fronts a [`PrimedForwarder`](src/utils/PrimedForwarder.sol): vanilla CREATE2 with constant initcode (only the deployer is baked in), so the user-facing address is identical on every chain. Priming injects the chain-specific (WETH) and user (authority, brand) configuration and makes the proxy CREATE the implementation itself at `CREATE(proxy, 1)` — chain-stable too. There is no delegatecall: the proxy forwards with regular calls, appending the original sender ERC-2771-style, and moves funds across the boundary (ETH travels with the forwarded call value; ERC-20 deposits are pulled through the proxy so allowances target the user-facing address). The browser deploy performs the same proxy + prime steps, so browser and Forge deployments stay byte-identical.

### Modular deployment

[`script/DeployModular.s.sol`](script/DeployModular.s.sol) deploys the full topology deterministically via CreateX (authority, core, bridge, Axelar adapter) with the salts documented in the script; `PROFILE=minimal` deploys only authority + core. Positions and the bridge register before the optional handoff flags:

```sh
DEPLOYER=0x… forge script script/DeployModular.s.sol --broadcast --rpc-url mainnet
DEPLOYER=0x… PROFILE=minimal forge script script/DeployModular.s.sol --broadcast --rpc-url mainnet
DEPLOYER=0x… FINALIZE=1 RENOUNCE=1 forge script script/DeployModular.s.sol --broadcast --rpc-url mainnet
```

`WETH_VAULT`/`USDC_VAULT` optionally register EIP-4626 reserve positions. Deterministic addresses are fork-verified in `test/DeployModular.fork.t.sol` and mirrored by the unit suite. Legacy deployments remain immutable and supported; migration means deploying the new topology, never upgrading an existing address in place. The dashboard detects the topology from `authority()`, shows authority/finalized/bridge status, gates admin controls through the authority module, routes cross-chain and withdrawal calls to the right contract, and can deploy a minimal modular profile from the browser.

### Deployment cost estimates

[`estimate-gas.sh`](estimate-gas.sh) measures initial deployment and reuse costs on fresh forks of all four chains and writes the durable report to [`research/deploy-gas-costs.md`](research/deploy-gas-costs.md) plus machine-readable `public/deploy-gas.json` (which the deploy panel displays when present). It covers legacy fresh/reuse, modular full fresh/reuse, the finalize+renounce handoff, and the minimal modular profile; both deploy scripts are idempotent, so the reuse runs measure exactly what re-running costs (zero). After the handoff, permissionless reuse costs no deployment gas at all.

Headline figures (gas is stable across runs; native/USD costs vary with gas price — the report has both, plus four-chain totals in ETH and USD): legacy ≈7.06M gas/chain, modular full ≈10.03M gas/chain, modular minimal ≈5.52M gas/chain, handoff ≈86k gas, module-level reuse sharing the canonical authority/bridge/adapter ≈5.26M gas/chain (−48%), and permissionless reuse after the handoff = 0. All figures include the primed forwarder (vanilla CREATE2 + prime), so the user-facing token address is identical on every chain.

## Deployment

[`script/Deploy.s.sol`](script/Deploy.s.sol) deploys the token and an ERC-7786 `AxelarGatewayAdapter` (OpenZeppelin community contracts) deterministically via CreateX, then links the token's counterparts on Ethereum, Optimism, Arbitrum, and Base. [`deploy.sh`](deploy.sh) runs it on all four chains; by default, when the deployer is short on native gas it opens a pre-filled Relay exact-output swap in your browser and waits for the funds to land.

For unattended deployment, explicitly provide the deployer key and enable automatic Relay top-ups. The script validates that the key belongs to the supplied address, requests an exact-output native quote, signs only Relay's returned transaction steps, waits for the destination balance, and then deploys:

```sh
AUTO_TOP_UP=1 RELAY_API_KEY=… DEPLOYER_PRIVATE_KEY=0x… ./deploy.sh <deployer address>
```

`RELAY_API_KEY` is required by the current Relay quote API; `VITE_RELAY_API_KEY` is the corresponding public-client setting for the browser panel. Never commit or expose `DEPLOYER_PRIVATE_KEY`; without `AUTO_TOP_UP=1`, the key is not used. Omit `AUTO_TOP_UP` for the browser-wallet/manual top-up flow:

```sh
./deploy.sh <deployer address>
```

The gateway research and addresses live in [`research/erc7786-gateways.md`](research/erc7786-gateways.md).

## Dashboard setup

Install the frontend dependencies:

```sh
npm install
```

Create a local environment file from [`.env.example`](.env.example):

```sh
cp .env.example .env
```

Set `VITE_TOKEN_ADDRESS` to the deployed `Token` address when connecting to an existing deployment. It may be left empty when using the dashboard's Deploy Token panel. Vite embeds `VITE_*` values at build time, so the configured address is not editable at runtime; after a wallet deployment, the Use this deployment button can select that address for the current browser session. The dashboard includes the four networks targeted by `script/Deploy.s.sol` (Ethereum, Optimism, Arbitrum, and Base) and uses the same deterministic address on each. Set `VITE_CHAIN_IDS` to narrow the list and `VITE_DEFAULT_CHAIN_ID` to choose the initial network. The optional per-network `VITE_RPC_URL_*` values override the built-in public RPCs for read-only access; the wallet can switch networks from the header selector.

Run the dashboard locally:

```sh
npm run dev
```

Create a production build with the configured address embedded:

```sh
npm run build
npm run preview
```

The UI supports injected EIP-1193 wallets and EIP-6963 multi-wallet discovery. It reads token metadata, balances, allowances, and cross-chain links, and provides forms for every public transaction on `Token`: ERC-20 transfers/approvals, deposits and withdrawals, cross-chain transfers, and the ERC-7786 `receiveMessage` gateway entrypoint. The Deploy Token panel embeds the Forge-generated creation bytecode, uses CreateX's guarded salt on production networks for the same deterministic address as `script/Deploy.s.sol`, and falls back to direct contract creation on local networks where CreateX is absent. Before sending, it estimates the deployment gas; if the target chain is short, it automatically requests a Relay exact-output native swap from another funded configured chain, has the connected wallet sign the returned transaction, waits for delivery, and continues deployment. Configure Relay's public client key as `VITE_RELAY_API_KEY` for this browser flow. It can submit the resulting deployment to Sourcify v2 with the exact Forge standard-json build input; verification is best-effort and can produce a partial match when metadata hashes are disabled.

Deployment copies can be configured entirely through the URL query string, without rebuilding the app:

```text
/?salt=my-copy&name=My%20Token&symbol=MTK
```

Plain-text salts are hashed to the CreateX salt; a 32-byte `0x…` salt is accepted directly. The values prefill the deployment form and change the predicted/deployed address. Click **Use this deployment** afterward to point the dashboard at the new copy for the current session. Cross-chain forms take a destination chain and recipient, rebuild the exact Axelar `callContract` payload, and can chain a `payNativeGasForContractCall` to the Axelar gas service so destination execution is prepaid (overridable via `VITE_GAS_SERVICE_ADDRESS`). Owner-only controls (`addChain`, margin management, ownership transfer, and ownership renunciation) are shown only after the connected account matches `owner()` on-chain; they are hidden from other accounts. `receiveMessage` is expected to revert for ordinary wallets that are not authorized gateways.

## Browser tests

Install the Playwright browser once, then run the end-to-end suite:

```sh
npx playwright install chromium
npm run test:e2e
```

The suite starts Anvil, deploys `Token`, serves the Vite app with the local address, injects two EIP-6963 test wallets, and verifies reads, owner gating, transfers, cross-chain gas prepayment, and a browser-wallet deployment whose runtime bytecode matches both the Forge artifact and the Forge-style Anvil deployment. The TypeScript CreateX prediction is also checked against the known Forge deployment address with `npm run test:unit`. `npm run dev` and `npm run build` run `forge build` first and generate the browser verification asset.

## License

This project is dedicated to the public domain and triple-licensed under [CC0 1.0](LICENSE.CC0), [the Unlicense](LICENSE.UNLICENSE), and [WTFPL v2](LICENSE.WTFPL) — use it under whichever you prefer (see [LICENSE](LICENSE)). Copy it, fork it, rebrand it, ship it: no permission needed, no attribution required. Third-party dependencies (e.g. OpenZeppelin contracts under `lib/`) keep their own licenses.
