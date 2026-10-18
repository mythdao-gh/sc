# Modular token architecture plan

**Status**: proposed
**Version**: 1
**Date**: 2026-10-15

**Verdict**: Build a new modular deployment shape instead of adding more features to the monolith. Keep the core responsible for ERC-20 balances, supply, reserve accounting, and guarded module calls. Move passive positions and cross-chain transport into modules.

**Cost**: This adds a module host, reserve-position interfaces, an ERC-4626 adapter, a bridge module, new deployment topology, and a second verification layer. Existing immutable deployments remain supported rather than being migrated in place.

**Next action**: Build the core/module seam with a fake synchronous position module. Prove supply, reserve, and withdrawal postconditions before integrating a real vault or bridge.

## 1. Requirements

- **R-1 Smaller core with a capability seam** — user request; current token combines ERC-20 accounting, reserve management, ownership, and ERC-7786 transport.
- **R-2 Permissionless module-managed mode** — user request; native ownership must be safely renounced after setup.
- **R-3 Passive position accounting** — user request; reserves must be usable in places that can produce passive advantage without hiding losses.
- **R-4 EIP-4626 vault support** — user request; [EIP-4626](https://eips.ethereum.org/EIPS/eip-4626) defines the external vault interface.
- **R-5 Extensible strategy adapters** — user request; future lending, staking, or liquidity positions must not enlarge the core.
- **R-6 Cross-chain transport as a module** — user request; current ERC-7786 and Axelar behavior is built into the token.
- **R-7 Deployment, UI, and compatibility path** — repository constraint; existing deployments are immutable and the dashboard knows the current monolith ABI.

## 2. The approach, requirement by requirement

### R-1 Smaller core with a capability seam

- **Approach**: Keep ERC-20 balances, total supply, reserve valuation, checked minting, checked burning, and user deposit/withdrawal accounting in the core. Add a narrow capability-scoped module interface instead of delegatecall or arbitrary module calls.
- **Touches**: token core, module host, reserve accounting, deployment topology.
- **Test seam**: the core interface with fake modules and mock ERC-20 assets.
- **Acceptance**: [ ] core works without bridge code  [ ] modules cannot mint or burn without a capability  [ ] supply and reserve invariants hold  [ ] no arbitrary external call path exists
- **Hard part**: granting modules enough authority to manage state without recreating an owner with unrestricted power.

### R-2 Permissionless module-managed mode

- **Approach**: Authorization is itself a module seam. The core delegates every administrative check to an `IAuthorityModule`: an owned adapter whose owner may be an EOA or multisig, a governance adapter, or a null adapter that authorizes nothing. Bootstrap configures modules, finalization freezes the set after health checks, and renunciation points the core at the null adapter.
- **Touches**: authority seam, module registry, capability state, deployment setup, dashboard status.
- **Test seam**: an integration test that finalizes the handoff and calls the module paths from unrelated accounts.
- **Acceptance**: [ ] handoff rejects unhealthy modules  [ ] authority becomes the null module  [ ] configured modules still operate  [ ] authority-gated paths cannot operate  [ ] the handoff cannot be reversed  [ ] multisig and governance plug in without core changes
- **Hard part**: preventing a premature renunciation from permanently freezing deposits, withdrawals, reserves, or safety controls.

### R-3 Passive position accounting

- **Approach**: Define a position module that binds one underlying asset to synchronous positions. It reports realizable managed assets and can move assets into or out of positions. The core values an asset as idle balance plus the registered position value.
- **Touches**: reserve valuation, position registry, withdrawal liquidity, asset movement.
- **Test seam**: a fake position module that can earn yield, lose value, and refuse liquidity.
- **Acceptance**: [ ] yield increases the exchange value  [ ] losses reduce the exchange value  [ ] one position is not counted twice  [ ] deposits use pre-operation value  [ ] unready liquidity causes a revert
- **Hard part**: defining a realizable value that cannot silently diverge from the asset balance available in the same transaction.

### R-4 EIP-4626 vault support

- **Approach**: Add an adapter for synchronous EIP-4626 vaults. It uses `asset`, `totalAssets`, `preview`, and `max` methods for planning, then measures the actual asset balance delta. A withdrawal succeeds only when the expected underlying balance is immediately present.
- **Touches**: EIP-4626 adapter, safe token transfers, preview and limit handling, vault integration tests.
- **Test seam**: a mock EIP-4626 vault with fees, rounding, limits, yield, losses, and changing share prices.
- **Acceptance**: [ ] compliant vaults can receive reserves  [ ] `totalAssets` affects exchange value  [ ] preview and max limits are respected  [ ] withdrawal returns at least the expected balance delta  [ ] short or delayed output reverts atomically  [ ] fee and rounding behavior is covered
- **Hard part**: EIP-4626 previews are estimates, and some vaults are asynchronous or manipulable; the first adapter must reject those cases rather than promise instant liquidity.

### R-5 Extensible strategy adapters

- **Approach**: Reuse the position interface for lending, staking, liquidity, and other passive strategies. Keep protocol-specific valuation and exit logic inside adapters. Ship the EIP-4626 adapter first and leave future adapters outside the core.
- **Touches**: adapter interface, module registry, strategy documentation, mock integrations.
- **Test seam**: the same position interface with independent fake adapters.
- **Acceptance**: [ ] a new adapter needs no core change  [ ] each adapter names one underlying asset  [ ] every adapter reports and exits synchronously  [ ] strategy losses are reflected  [ ] an adapter cannot move another asset  [ ] permissionless operation cannot bypass the registry
- **Hard part**: third-party strategy risk cannot be solved by the core; registration, valuation, liquidity, and emergency behavior must be explicit.

### R-6 Cross-chain transport as a module

- **Approach**: Remove cross-chain inheritance and link storage from the core. A bridge module owns gateway links, ERC-7930 encoding, message authorization, replay protection, and remote configuration. It uses only capability-scoped core burn and mint calls.
- **Touches**: bridge module, ERC-7786 adapter, gateway authorization, core mint and burn capabilities, cross-chain deployment.
- **Test seam**: the existing mock gateway and Axelar fork tests routed through the bridge module.
- **Acceptance**: [ ] core has no bridge entrypoints  [ ] bridge sends burn exactly once  [ ] only an authorized remote message can mint  [ ] replay protection remains intact  [ ] payload and destination checks remain unchanged  [ ] non-bridge modules cannot mint or burn
- **Hard part**: preserving the current Axelar message semantics while removing bridge assumptions from the core and keeping deterministic addresses explainable.

### R-7 Deployment, UI, and compatibility path

- **Approach**: Add a modular deployment profile that deploys the core, registry, reserve modules, and optional bridge module as separate contracts. Keep the old monolith ABI and dashboard path for existing addresses. Teach new deployments to report module capabilities and ownerless status.
- **Touches**: deployment script, deterministic salts, frontend ABI and discovery, browser tests, migration documentation.
- **Test seam**: local Anvil deployment plus Forge unit, invariant, fork, and browser comparison tests.
- **Acceptance**: [ ] minimal core can deploy without a bridge  [ ] full profile configures passive and bridge modules  [ ] permissionless finalization is reproducible  [ ] old deployments still work  [ ] UI routes module actions correctly  [ ] deterministic addresses are documented and tested
- **Hard part**: the new topology changes addresses and transaction surfaces, so migration must be explicit rather than pretending the immutable monolith can be upgraded.

## 3. Phases

### Phase 1 — A core that can be managed by a module

**Covers**: R-1 Smaller core with a capability seam and R-3 Passive position accounting.

**Goal**: A minimal core can use a fake position module and complete a deposit and withdrawal while preserving supply and reserve invariants.

**Tasks**

- Define capability-scoped core and module interfaces
- Move reserve valuation behind one managed-balance path
- Add a fake synchronous position module with yield and loss modes
- Route deposit and withdrawal through idle and positioned assets
- Prove conservation with unit, fuzz, and invariant tests

**Proof**: Forge tests show the core works without bridge code, counts position value once, and reverts when expected liquidity is unavailable.

**Not here**: EIP-4626-specific behavior, permissionless finalization, and cross-chain transport.

### Phase 2 — A vault position that pays out immediately

**Covers**: R-4 EIP-4626 vault support and R-5 Extensible strategy adapters.

**Goal**: A compliant EIP-4626 vault can hold reserves, accrue value, and satisfy a synchronous withdrawal or revert atomically.

**Tasks**

- Implement the EIP-4626 position adapter
- Use preview and max methods without treating them as guarantees
- Measure actual asset deltas around deposits and withdrawals
- Add a mock vault for fees, rounding, limits, yield, and loss
- Document synchronous-only and unsupported asynchronous vaults

**Proof**: Integration tests show expected balance deltas, correct rounding, and atomic failure for short or delayed output.

**Not here**: production protocol adapters, cross-chain messages, or ownerless module handoff.

### Phase 3 — Ownership becomes a bootstrap step

**Covers**: R-2 Permissionless module-managed mode.

**Goal**: The configured module set can manage the core after native ownership is irreversibly renounced.

**Tasks**

- Add the authority-module seam with owned and null adapters
- Add bootstrap, configured, and finalized module states
- Health-check position modules before allowing finalization
- Route margin, position, and module administration through the authority
- Add the one-way renunciation to the null authority and handoff events
- Test arbitrary callers against every permissionless operation

**Proof**: An integration test observes the null authority, successful module operations, rejected authority paths, and an irreversible handoff.

**Not here**: adding new modules after finalization or changing strategy valuation semantics.

### Phase 4 — Bridging leaves the core

**Covers**: R-6 Cross-chain transport as a module.

**Goal**: A bridge-free core and a separately configured ERC-7786 bridge module preserve current cross-chain behavior.

**Tasks**

- Remove bridge inheritance and link state from the core
- Implement bridge send, receive, authorization, and replay handling
- Restrict bridge mint and burn calls with explicit capabilities
- Port mock gateway, invariant, and Axelar fork coverage
- Compare old and new payload and destination semantics

**Proof**: The bridge module passes existing mock and fork assertions while a core-only deployment compiles and tests without gateway dependencies.

**Not here**: a second bridge provider, asynchronous bridge settlement, or bridge-specific yield strategies.

### Phase 5 — Deploy and use both topologies

**Covers**: R-7 Deployment, UI, and compatibility path, and hardens R-1 Smaller core with a capability seam, R-2 Permissionless module-managed mode, R-4 EIP-4626 vault support, and R-6 Cross-chain transport as a module.

**Goal**: A user can deploy a minimal or full modular topology, finalize it when desired, and use it through the dashboard without breaking old deployments.

**Tasks**

- Add modular deployment profiles and deterministic module salts
- Register positions and the bridge before optional finalization
- Add module capability discovery and ownerless status to the dashboard
- Route vault and bridge actions through their module addresses
- Add migration, safety, and configuration documentation
- Compare modular and legacy deployments in Forge and browser tests

**Proof**: Full local deployment, browser flows, Forge invariants, and fork tests pass for the modular profile; the legacy profile remains green.

**Not here**: proxy upgrades, automatic strategy selection, or unreviewed production protocol adapters.

## Changelog

- 2026-10-15 — v1 — Created from the modularity, permissionless ownership, EIP-4626, passive position, and bridge extraction request.
- 2026-10-15 — v1.1 — Phase 1 landed: capability seam, managed-balance accounting, fake position adapter, and invariants (`eae6de4`).
- 2026-10-15 — v1.2 — Phase 2 landed: EIP-4626 adapter with delta-verified synchronous withdrawals, mock vault coverage for fees, limits, yield, loss, and asynchronous failure.
- 2026-10-15 — v1.3 — Phase 3 landed with an approved design change: ownership became the `IAuthorityModule` seam (owned, governance, or null adapters) instead of `Ownable` renunciation.
- 2026-10-15 — v1.4 — Phase 4 landed: ERC-7786 bridge module with local replay guard, authority-gated links, and net-outstanding mint cap; the fork-parity test passed once fork RPC access recovered.
- 2026-10-15 — v1.5 — Phase 5 landed: `script/DeployModular.s.sol` with deterministic salts (fork-verified), browser build assets and unit-tested address predictions, dashboard topology detection with authority gating and bridge discovery, module-aware routing, and e2e coverage of both topologies (10/10 Playwright specs). `NullAuthority` gained an `isNullAuthority()` marker for honest permissionless labeling.
- 2026-10-15 — v1.6 — Durable gas estimator (`estimate-gas.sh`) measures fresh, reuse, handoff, minimal, and shared-adapter deployments on all four chains; report committed at `research/deploy-gas-costs.md` with `public/deploy-gas.json` for the dashboard.

## Phase 6 — Unbound modules (multi-tenant sharing)

Approved direction: modules must be reusable across cores. The module loses its per-core
binding; the core becomes a parameter.

**Design decisions** (settled here, not reopened in tasks):

1. **Authority**: `IAuthorityModule.isAuthorized(core, caller, selector)` adds the core
   parameter. `OwnedAuthority` keeps `ownerOf[core]`; a core claims its owner slot in its
   constructor via `claim(owner)` (first write wins, keyed by `msg.sender`, so deterministic
   addresses cannot be front-run). `NullAuthority` unchanged in behavior.
2. **Bridge**: the bridge drops its immutable core. Sends name the core explicitly
   (`crosschainTransfer(core, to, amount)`); receives carry the core inside the payload
   (`…, amount, core`). Dispatch validation stays with the core's own module registry —
   the bridge keeps no per-core registry at all. Bridge links become bridge-operator
   config (the bridge gets its own operator), since tenants share them.
3. **Positions**: `IPositionModule` becomes core/asset-explicit:
   `totalAssets(core, asset)`, `deposit(asset, assets)`, `withdraw(asset, assets, receiver)`.
   The shared EIP-4626 module holds `(core, asset) → vault + shares`; vault binding is set
   by the core's authority through the module. The core's per-asset module registration is
   unchanged.
4. **Timing**: landed only after the bound-module gas baseline is measured and committed,
   so the savings from sharing are quantified against a committed baseline.

**Phases**: 6a authority unbind, 6b bridge unbind, 6c position unbind, 6d deploy/estimator/UI
refresh. Each commits separately.

**Status**: landed (`295615e`, `8486a76`, `8206822`, plus the 6d estimator/report refresh).

## Phase 7 — Bootstrap authority data, per-asset shared positions, native ETH, CREATE3 proxies

User-directed structural changes; each sub-phase commits separately.

1. **7a Authority bootstrap data**: the core constructor takes arbitrary
   `bytes authorityData` forwarded to `authority.claim(data)`, so a deployment can start
   on a more advanced authority (not just `OwnedAuthority`). `RoleAuthority` (per-core
   admin + operator set, bootstrap data = `abi.encode(admin, operators[])`) ships as the
   demonstration. `IPositionModule`-side interfaces unchanged.
2. **7b Per-asset shared position modules**: position modules are per-asset again
   (`ERC4626PositionModule(asset, vault)`), but one instance is shared by every core
   depositing that asset: the module keeps a per-core share ledger, and yield/loss
   accrues pro-rata to all participating cores, denominated transparently in the base
   asset (shares are minted/burned under the hood; cores only ever see base-asset
   amounts). The core re-verifies `module.asset() == asset` on registration.
3. **7c Transparent ETH wrapping**: both `Token` and `ModularTokenCore` hold a `weth`
   config and expose `depositEth(target)` (payable; wraps to WETH and credits shares)
   and `withdrawEth(amount, target)` (burns, unwraps WETH, sends native ETH). Plain ETH
   transfers to the contract auto-deposit (transparent wrapping); WETH's unwrap sends
   are accepted without re-depositing.
4. **7d CREATE3 bootstrap proxy**: a `BootstrapProxy` deployed via CreateX
   `deployCreate3` (address depends only on the salt, never the initcode) receives its
   implementation plus per-chain bootstrap config in a second step
   (`bootstrap(impl, data)`, one-time, gated by its immutable bootstrapper) and then
   delegates. Token/core name, symbol, owner/authority(+data), and WETH live in proxy
   storage via an `initialize` entrypoint, so per-chain configuration (e.g. each chain's
   WETH) no longer perturbs the user-facing address: the address is stable across all
   chains for all brands. Deploy scripts deploy impl (CREATE2) + proxy (CREATE3) +
   bootstrap; TypeScript predicts the CREATE3 address for the UI.

**Status**: landed — 7a+7c `2dcdbc1` (authority bootstrap data, RoleAuthority, call-data-aware
isAuthorized, ETH/WETH wrapping), 7b `c0e5ebb` (per-asset shared positions), 7d reworked as
`95616bc` (PrimedForwarder: vanilla CREATE2 + prime, no CREATE3/delegatecall; regular-call
forwarding with ERC-2771 sender suffix; funds cross the boundary via call value and
pullFrom; authority claims route through the proxy so the user-facing address is the key).

## Phase 8 — Fee recipient as a property of the authority module

Fee distribution moves out of the core into the authority, so complicated setups work
through the authority seam instead of a single core-side address.

1. **Interface**: `IAuthorityModule.feeRecipient(core) view returns (address)`. The core
   mints deposit fees to that address (zero address = burn the fee: value accrues to all
   holders — the NullAuthority/permissionless mode). The core's own `feeRecipient` storage
   and `setFeeRecipient` are removed.
2. **OwnedAuthority** is the owner-fee base: fees go to the single defined recipient
   (the core's owner).
3. **RoleAuthority** splits fees across configured recipients (admin-set shares, in bps):
   it is its own fee recipient and `distribute(core, token)` pays out its balance pro-rata.
4. **GovernanceAuthority**: per-core staking pools over an arbitrary stake token;
   authority checks resolve to the core's designated governor; fees accumulate at the
   authority and pay out pro-rata by stake (reward-per-token accounting). Fee relay
   submodules decide the payout token: `DirectFeeRelay` pays fees in the core's token
   (setups that use the fee token directly), `UniswapFeeRelay` swaps fees into the stake
   token via Uniswap V3 first (more complex setups). Relays are per-core replaceable by
   the governor.
