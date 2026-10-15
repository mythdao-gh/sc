## 1. Where this task sits

- **Phase 5 — Deploy and use both topologies**, whose goal is minimal or full modular deployment usable from the dashboard.
- **This task moves R-7 Deployment, UI, and compatibility path** into the Forge deployment script.
- **Starts after**: Phase 4. **Waits on**: UI discovery and browser comparison tests.

## 2. What the developer needs to know

**Read first**

- `script/Deploy.s.sol` — the existing CreateX deployment and Axelar registration flow.
- `src/core/ModularTokenCore.sol` — constructor and registration surface.
- `src/modules/ERC7786BridgeModule.sol` — constructor and `addChain` authority path.
- `test/CreateX.fork.t.sol` — the guarded-salt prediction pattern.

**Settled**

- One script deploys authority, core, bridge, and adapter through CreateX with documented salts.
- `FINALIZE=1` freezes the module set; `RENOUNCE=1` points the core at the null authority.
- Positions register before any finalization; the legacy script stays untouched.

**Edges and seam**

- Touches a new modular deploy script and its fork test.
- Seam: the deploy script entry point; leaves the legacy deploy flow alone.

**Run**

- `forge fmt --check`
- `forge test --match-contract DeployModularForkTest`

**Unknowns**

- CreateX address prediction for chained constructor arguments. Stop if a predicted address cannot be reproduced.

## 3. The workflow

1. Read this brief and restate the deployment-profile task in one line.
2. Add the modular deploy script with deterministic salts for each contract.
3. Register the bridge and positions, then optionally finalize and renounce.
4. Predict addresses off-chain and prove them on a mainnet fork.
5. Run formatting and the fork suite.
6. Commit the completed Phase 5 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | full profile broadcast on a fork | predicted addresses match deployments | deploy script |
| 2 | rerun on the same fork | idempotent, no redeploy | deploy script |
| 3 | finalize and renounce enabled | authority is the null module | deploy script |
