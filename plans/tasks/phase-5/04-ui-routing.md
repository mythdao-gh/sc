## 1. Where this task sits

- **Phase 5 — Deploy and use both topologies**, whose goal is minimal or full modular deployment usable from the dashboard.
- **This task moves R-7 Deployment, UI, and compatibility path** into module-aware transaction routing.
- **Starts after**: discovery works. **Waits on**: the browser comparison tests.

## 2. What the developer needs to know

**Read first**

- `src/main.ts` — cross-chain form handlers and gas prepayment flow.
- `src/modules/ERC7786BridgeModule.sol` — the bridge entrypoints the UI must call.
- `test/ERC7786Bridge.axelar.fork.t.sol` — the payload semantics the UI must keep.

**Settled**

- In modular mode, cross-chain forms call the bridge module; Axelar gas prepayment uses the bridge as sender.
- Deposit and withdrawal forms use the canonical `withdraw` spelling on modular cores.
- In legacy mode every form behaves exactly as before.

**Edges and seam**

- Touches the dashboard write paths.
- Seam: the bridge module ABI; leaves the legacy token ABI untouched.

**Run**

- `npm run build`
- `npm run test:e2e:typecheck`

**Unknowns**

- The Axelar gas payload depends on the bridge as counterpart. Stop if the payload builder cannot take the module address cleanly.

## 3. The workflow

1. Read this brief and restate the routing task in one line.
2. Route modular cross-chain transfers through the bridge module.
3. Rebuild the gas payment payload around the bridge counterpart.
4. Use canonical withdraw spelling for modular cores.
5. Keep legacy paths unchanged and covered.
6. Run build and typecheck.
7. Commit the completed Phase 5 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | modular cross-chain transfer | bridge burns and routes message | bridge ABI |
| 2 | modular gas prepayment | payment matches bridge payload | gas service |
| 3 | legacy cross-chain transfer | unchanged legacy call | token ABI |
