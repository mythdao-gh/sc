## 1. Where this task sits

- **Phase 5 — Deploy and use both topologies**, whose goal is minimal or full modular deployment usable from the dashboard.
- **This task moves R-7 Deployment, UI, and compatibility path** into dashboard topology detection.
- **Starts after**: the deploy script and assets exist. **Waits on**: UI action routing.

## 2. What the developer needs to know

**Read first**

- `src/main.ts` — contract refresh, owner gating, and deploy panel behavior.
- `src/abi.ts` — the legacy ABI surface to extend.
- `src/core/ModularTokenCore.sol` — `authority`, `moduleSetFinalized`, `positionModule`, and events.

**Settled**

- `authority()` presence distinguishes a modular core from the legacy monolith.
- The bridge module is discovered from `ModuleRegistered` logs filtered by the mint/burn capability.
- Owner gating becomes authority gating: show admin controls only when the connected wallet passes `isAuthorized`.

**Edges and seam**

- Touches the dashboard state refresh and admin gating.
- Seam: the core's public views and events; leaves legacy behavior bit-identical.

**Run**

- `npm run build`
- `npm run test:e2e:typecheck`

**Unknowns**

- Log queries on public RPCs can be slow or limited. Stop if discovery needs an env override instead.

## 3. The workflow

1. Read this brief and restate the discovery task in one line.
2. Add modular core, authority, and bridge ABI entries.
3. Detect topology during contract refresh without breaking legacy detection.
4. Surface authority address, finalized flag, and permissionless status.
5. Gate admin controls through the authority module.
6. Run build and typecheck.
7. Commit the completed Phase 5 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | legacy token address | legacy dashboard, unchanged | refresh |
| 2 | modular core address | authority and module status shown | refresh |
| 3 | renounced modular core | admin controls hidden for everyone | authority gating |
