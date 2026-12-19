# `@mythdao/contract-api` — Abstracted contract interactions, with RAILGUN privacy

Status: **Phases A–E implemented** (commits 299ce26, b547287, 435eae8, c4fe90a,
0461a98) **plus the dashboard RAILGUN bootstrap** (src/railgun-session.ts):
lazy engine start (level-js IndexedDB + localforage artifact store),
signature-derived wallet credentials (one signature for encryption key +
mnemonic, a second for the shield key), provider load, and QuickSync balance
refresh — wired behind `resolveRailgunFunding`, with the e2e mock hook still
taking precedence in tests. Remaining follow-up: **Broadcaster submission** —
funding transactions are currently self-signed by the connected wallet (the
quote notes surface that the submitter is visible on-chain); Broadcaster
discovery goes through the POI node network and is not a simple SDK call.

## 1. Goal

A standalone package, `@mythdao/contract-api`, that gives any dApp a single API for
interacting with contracts through pluggable **interaction contexts**:

- **Direct** — the user's wallet signs and sends transactions (today's behavior).
- **RAILGUN** — interactions execute against a shielded private balance through
  RAILGUN cross-contract calls, optionally submitted by Broadcasters so the
  on-chain transaction cannot be linked to the user.
- **Extensible** — any future system that calls contracts under a special context
  (Flashbots bundles, Safe multisig, account-abstraction paymasters, remote
  signers, TEEs) plugs in through the same interface.

This repo (`sc`) becomes the first consumer: the dashboard and deployment flows
gain a "privacy mode" backed by the package, including **private deployments**
of the modular token stack.

## 2. Research summary (RAILGUN mechanics)

Sources: [docs.railgun.org developer guide](https://docs.railgun.org/developer-guide/llms.txt),
[Cross-Contract Calls](https://docs.railgun.org/developer-guide/wallet/transactions/cross-contract-calls),
[Transactions](https://docs.railgun.org/developer-guide/wallet/transactions),
[Cookbook overview](https://docs.railgun.org/developer-guide/cookbook/cookbook-overview),
[Railgun-Community/cookbook](https://github.com/Railgun-Community/cookbook).

Packages (npm, MIT): `@railgun-community/wallet` 11.x (browser/node wallet SDK),
`@railgun-community/engine` 9.8+ (advanced SDK), `@railgun-community/shared-models`
8.2.x (types, `NetworkName`, `NETWORK_CONFIG`), `@railgun-community/cookbook`
(recipe builder; ethers 6 peer dep).

**Cross-contract call flow** (the primitive we need):

1. **Unshield** — exact ERC-20 amounts leave the private balance into the
   generalized **Relay Adapt contract**. A **0.25% unshield fee** applies, so the
   amount available to the calls is `amount × (10000 − feeBps) / 10000`.
2. **Multicall** — an ordered array of `{to, data, value}` calls executes *from
   the Relay Adapt contract* in a single block. Any failure reverts everything.
   Approvals must happen inside the same multicall (Relay Adapt allowances are
   untrusted shared state; approve exact amounts as step 1 of the call set).
3. **Re-shield** — every output token address listed in
   `relayAdaptShieldERC20Recipients` returns to the private balance.
   **Any token not listed is unrecoverable** — completeness of this list is a
   funds-safety invariant the API must enforce by construction.

**Transaction pipeline** (all from `@railgun-community/wallet`):
`gasEstimateForUnprovenCrossContractCalls` → `generateCrossContractCallsProof`
(zk proof, **20–30s on slow devices**, progress callback) →
`populateProvedCrossContractCalls` → submit. Submission is either **self-signed**
(gas paid publicly by the submitter EOA — leaks it) or via a **Broadcaster**
(pays gas, takes an ERC-20 fee, preserves submitter anonymity).

**Chain coverage** (from `NetworkName` in shared-models 8.2.1): Ethereum, BNB
Chain, Polygon, Arbitrum, **Base**, Ethereum Sepolia, Polygon Amoy, Hardhat.
**Optimism is not supported.** RAILGUN contexts must therefore report themselves
unavailable on chain 10; our chain-support matrix is mainnet / arbitrum / base.

## 3. Critical design decision: private deployment ≠ deployment through Relay Adapt

Two of our invariants break if deployment calls are routed through Relay Adapt:

- `PrimedForwarder` binds `deployer` immutably at CREATE2 time and gates
  `prime()` on it. Through Relay Adapt, `msg.sender` is the shared Relay Adapt
  contract: **every RAILGUN user would share one deployer identity**, colliding
  on deployer-guarded CreateX salts, and `prime()` would be callable by anyone
  (Relay Adapt executes anyone's multicall).
- CreateX's permissionless deploy salt guarding is keyed on `msg.sender`; the
  guarded namespace would be Relay Adapt's, not the user's.

**Resolution: private funding + ephemeral deployer.** Private deployment is a
two-stage *pipeline*, not a single context swap:

1. **Funding stage (RAILGUN context):** unshield enough native token (or shield
   → transfer → unshield) to a freshly generated, never-before-used deployer EOA,
   submitted by a Broadcaster. The funding link between the user's identity and
   the ephemeral EOA is broken (only amount+timing metadata exists).
2. **Deployment stage (direct context):** the existing lazy/idempotent
   PrimedForwarder flow runs from the ephemeral EOA with unchanged semantics —
   same salts, same canonical addresses, same gas profile. The deployer's public
   key never touches the user's wallets.

This composes two contexts over one logical operation — the API must therefore
model **pipelines of context-bound stages**, not just single-context execution.

For non-deployment interactions, calls execute fine through Relay Adapt as long
as they don't bind identity to `msg.sender` (deposits to a fresh recipient
address, swaps, vault interactions, RAILGUN-native transfers). Admin calls that
*do* authenticate `msg.sender` (authority-gated ops) cannot be made private this
way — the authority sees Relay Adapt, not the governor/owner. The API's
`supports()` report must surface this per call (see §4).

## 4. Package design

### 4.1 Core model

```ts
type Address = `0x${string}`;

interface ContractCall {
  to: Address;
  data: Hex;
  value?: bigint;
  /** Declares ERC-20 tokens this call spends/receives — required for
      contexts that must pre-move funds (RAILGUN unshield/re-shield). */
  tokens?: {
    spends: { token: Address; amount: bigint }[];
    receives: { token: Address }[];   // every token the call can produce
  };
}

interface ExecutionQuote {
  gas: bigint;
  nativeCost: bigint;
  /** Context-specific fees, e.g. RAILGUN unshield fee + broadcaster fee. */
  contextFees: { token: Address; amount: bigint; label: string }[];
  /** Human-readable caveats: "0.25% unshield fee", "identity not hidden", … */
  notes: string[];
}

interface SupportReport {
  supported: boolean;
  /** Per-call blockers, e.g. "call authenticates msg.sender; Relay Adapt
      would be seen as the caller", "chain not covered by this context". */
  blockers: { call?: number; reason: string }[];
}

interface InteractionContext {
  readonly kind: string;                    // "direct" | "railgun" | …
  readonly chainId: number;
  supports(calls: ContractCall[]): Promise<SupportReport>;
  quote(calls: ContractCall[]): Promise<ExecutionQuote>;
  execute(calls: ContractCall[], opts?: ExecuteOpts):
    AsyncGenerator<ExecutionEvent, ExecutionResult>;
}

type ExecutionEvent =
  | { phase: "prepared" }
  | { phase: "proving"; progress: number }        // RAILGUN: 20–30s window
  | { phase: "broadcasting" }                     // handed to a Broadcaster
  | { phase: "submitted"; txHash: Hex }
  | { phase: "confirmed"; txHash: Hex }
  | { phase: "failed"; error: Error };

interface ExecutionResult {
  txHashes: Hex[];
  receipts: TransactionReceipt[];
}
```

### 4.2 Registry and contexts

```ts
interface ContextFactory {
  kind: string;
  chains: number[];                          // supported chainIds
  create(deps: ContextDeps): Promise<InteractionContext>;
}

declare function registerContext(factory: ContextFactory): void;
declare function availableContexts(chainId: number): ContextDescriptor[];
declare function resolveContext(kind: string, chainId: number,
  deps: ContextDeps): Promise<InteractionContext>;
```

- **`DirectContext`** — wraps a viem `WalletClient`; sequential sends, one
  receipt per call. This is a straight extraction of the dashboard's current
  write path, which proves the abstraction against real usage first.
- **`RailgunContext`** — optional entry point (`@mythdao/contract-api/railgun`) with
  peer deps on the `@railgun-community/*` packages so direct-only consumers
  never install the zk stack. Internals:
  - engine bootstrap (`startRailgunEngine` with QuickSync; LevelDB in Node,
    IndexedDB in browser; artifact store for proving keys),
  - wallet management (create from mnemonic / derive encryption key from an
    injected wallet's `signMessage`),
  - `shield` / `unshield` / private transfer helpers,
  - `execute()` — derives unshield amounts from the declared `tokens.spends`
    (padded for the 0.25% fee), **asserts every received token is listed for
    re-shielding** (the funds-safety invariant), runs the
    estimate → prove → populate pipeline with progress events, and submits via
    Broadcaster by default (self-signing behind an explicit flag with a
    privacy warning).

### 4.3 Pipelines

```ts
interface PipelineStage {
  name: string;
  context: InteractionContext;
  calls: (prev: StageOutput[]) => Promise<ContractCall[]>;
}

declare function runPipeline(stages: PipelineStage[]):
  AsyncGenerator<PipelineEvent, PipelineResult>;
```

The private-deployment pipeline is the reference implementation:
`railgun.fund(ephemeral)` → `direct.deploy(ephemeral, …)` — see §5.

### 4.4 Layout

The package lives **inside this repo** for now (decided): an npm-workspaces
`packages/` layout, with the root package gaining `"workspaces":
["packages/*"]` so the dashboard imports `@mythdao/contract-api` directly with no
publishing step. Extraction to a standalone repo stays possible later — nothing
in the package may import from outside `packages/contract-api`.

```text
packages/contract-api/
  package.json            # name @mythdao/contract-api, MIT, tsup build, exports:
                          #   "." core, "./railgun" RAILGUN entry (peer deps)
  src/
    core/                 # types, registry, DirectContext, pipeline runner
    railgun/              # RailgunContext, shield/unshield, broadcaster client
    testing/              # MockContext + Anvil fixtures for consumers' tests
```

Browser + Node compatible from day one (the dashboard is a browser app; Forge
scripts stay Solidity and out of scope).

## 5. Integration with this repo

- `src/deploy.ts` gains a context parameter; today's direct behavior is the
  default and stays byte-identical.
- Deployment UI: a **"private deployment"** mode that (a) creates/loads the
  user's RAILGUN wallet, (b) walks the funding pipeline to an ephemeral deployer
  EOA, (c) runs the unchanged lazy deployment from that EOA, (d) sweeps leftover
  gas back into the shielded balance. The deterministic address properties are
  untouched — the ephemeral EOA is just a different `msg.sender`.
- Interaction UI: context picker (direct / RAILGUN where available), quote
  display including context fees, `supports()` blockers rendered as warnings
  (e.g. authority-gated actions show "not available privately").
- Chain matrix: RAILGUN offered on mainnet / arbitrum / base; disabled with an
  explanation on optimism.

## 6. Phases

**Phase A — package scaffold + direct context.** Repo setup, build/test tooling,
core types, registry, `DirectContext`, `MockContext` test kit. The dashboard's
write path is ported to it first as proof of the abstraction (no behavior
change; existing e2e suite must stay green).

**Phase B — RAILGUN context.** Engine bootstrap, wallet creation/import,
shield/unshield/private-transfer, and `execute()` over cross-contract calls with
the funds-safety assertion, Broadcaster submission, and proof-progress events.
Validated against a local Hardhat-network deployment of the RAILGUN contracts
(the `Hardhat` NetworkName exists for exactly this) and a Sepolia fork.

**Phase C — private deployment pipeline.** Ephemeral-deployer funding stage +
direct deployment stage + leftover sweep, end-to-end: a modular stack deployed
with no on-chain link to the funder, landing at the same deterministic
addresses a public deployment would produce.

**Phase D — dashboard integration.** Privacy-mode UX per §5, quote/fee display,
blocker surfacing, Playwright coverage with `MockContext` (RAILGUN engine is too
heavy for CI e2e; contract-level coverage lives in Phase B's fork tests).

**Phase E — extensibility proof.** One more context to validate the interface —
a minimal remote-signer or Safe-style batching context — confirming a third
party can integrate "contracts called under a special context" without touching
core.

## 7. Risks & open questions

- **Repo location / publishing.** **Decided:** inside this repo at
  `packages/contract-api` (npm workspaces). Publishing to npm under `@gkgo`
  is deferred until the API stabilizes; the package must stay import-clean
  (no repo-internal imports) so extraction is a `git mv`, not a refactor.
- **Optimism gap.** No RAILGUN support on chain 10 — privacy mode is a 3-chain
  feature unless RAILGUN adds Optimism.
- **UX cost of privacy.** 20–30s proving time, 0.25% unshield fee each way,
  Broadcaster fee in ERC-20s, and one-time engine/artifact download (~tens of
  MB). Quotes must surface all of it before execution.
- **Funds safety.** The re-shield completeness invariant (§2) is enforced in
  `RailgunContext.execute` and fuzzed in tests with dust-producing mock calls.
- **Broadcaster availability.** Submission degrades to self-signing with a clear
  privacy warning when no Broadcaster serves the chain/fee token.
- **Ephemeral deployer sweep.** Leftover native gas on the ephemeral EOA is
  unshield-linked to it only; sweeping back into RAILGUN keeps the trail cold.

---

## Phase F — Fully-private deployments through Relay Adapt (designed; contract primitive implemented)

Verdict after research: **feasible**, and the earlier "private deployment ≠
Relay Adapt" conclusion was wrong on the CreateX side. Three findings:

1. **CreateX random-salt deploys are sender-independent.** Our brand-derived
   salts guard to `keccak256(abi.encode(salt))` with no msg.sender binding
   (fork-verified in test/CreateX.fork.t.sol), so `deployCreate2` from Relay
   Adapt lands at the identical address as a direct deploy.
2. **The PrimedForwarder deployer gate was the only real blocker**, and it is
   not msg.sender-bound by necessity: the deployer is baked into initcode we
   choose. PrimedForwarder v2 adds signature-gated priming (below), so the
   deployer can be an unfunded, never-transacting, unlinkable one-time keypair
   generated client-side.
3. **Gas privacy needs a Broadcaster**, and the protocol is a concrete package:
   `@railgun-community/waku-broadcaster-client-web` (Waku discovery + fee
   quotes + `BroadcasterTransaction.create(...).send()`), with
   `calculateBroadcasterFeeERC20Amount` from the wallet SDK. The broadcaster
   fee is paid in an ERC-20 from the shielded balance inside the same
   transaction; nothing the user controls ever appears on-chain.

### PrimedForwarder v2: signature-gated priming

`prime(bytes creationCode, bytes config, bytes signature)` joins the existing
2-arg direct path (msg.sender == deployer, unchanged). With a non-empty
signature, the deployer is recovered via EIP-191 over
`keccak256(abi.encode(proxy, keccak256(creationCode), keccak256(config)))`;
the recovered address must equal the immutable deployer. Binding to the proxy
address prevents cross-proxy replay while staying chain-agnostic (the proxy
address is chain-stable by construction, so one signature authorizes the same
deployment on every chain). The batch stays squat-proof: a griefer can
pre-deploy the proxy (our flow skips it idempotently) but cannot prime it
without the deployer key.

### The private batch (one RAILGUN cross-contract transaction)

1. `CreateX.deployCreate2(proxySalt, initcode(deployer = D))` — skipped
   client-side when the proxy already exists.
2. `proxy.prime(creationCode, config, sig)` — config carries the FINAL
   authority/owner/WETH/brand, so no authority-gated follow-up is needed for a
   minimal deploy (prime straight onto NullAuthority for born-permissionless).

Addresses are fully precomputable client-side (proxy = CREATE2 of salt +
initcode(D); impl = CREATE(proxy, 1)) and are displayed before anything is
sent. No ERC-20 flows except the broadcaster fee; no native value; every call
executes with Relay Adapt as msg.sender, which is safe precisely because
nothing in the batch authenticates msg.sender.

Authority-gated *setup* calls (margins, links) cannot join the batch (they
authenticate msg.sender, which is Relay Adapt). Options, in order of
preference: prime the final configuration so setup is unnecessary; run setup
in a follow-up transaction from the owner; or a future SignatureAuthority
module that verifies owner signatures from trailing calldata.

### Ownership privacy tiers (user-facing)

- **Unlinked funding, public owner** — the prime config names the user's public
  EOA as owner; only the funding/gas trail is private.
- **Fully unlinked** — owner is a fresh key generated client-side; the token's
  entire on-chain footprint is attributable to nobody. (Authority rotation
  later requires that key.)

### Dashboard modes

Three execution modes: Public (direct), Private funding (ephemeral deployer,
shipped), Fully private (this phase: Relay Adapt batch + broadcaster).

### Work items

- [x] PrimedForwarder v2 signature-gated prime + tests
- [x] Re-anchor deterministic addresses + refresh the gas report (initcode
      changes move every proxy/impl address)
- [x] WakuBroadcasterClient adapter behind the package's BroadcasterClient
      interface (discovery, fee selection, BroadcasterTransaction)
- [x] RailgunContext: broadcaster fee handling for zero-spend batches — the
      fee is a private output in the proof (not an unshield), with
      feeTokenDetails plumbed into the SDK's iterative gas estimation
- [x] Dashboard: "Fully private" mode — generate D, precompute/display
      addresses, build the batch, execute via RailgunContext
- [ ] Live-network validation of the broadcaster path (Waku peering + a real
      shielded balance) — all logic is unit/fork/e2e-tested with mocks, but
      the Waku network path has no local harness
