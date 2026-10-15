## 1. Where this task sits

- **Phase 5 — Deploy and use both topologies**, whose goal is minimal or full modular deployment usable from the dashboard.
- **This task moves R-7 Deployment, UI, and compatibility path** into end-to-end proof.
- **Starts after**: discovery and routing work. **Waits on**: documentation.

## 2. What the developer needs to know

**Read first**

- `tests/e2e/server.mjs` — how the Anvil deployment fixture is built.
- `tests/e2e/dashboard.spec.ts` — the existing wallet and deployment tests.
- `tests/unit/deploy-address.test.mjs` — the Forge-parity assertion pattern.

**Settled**

- The e2e server deploys a full modular profile on Anvil alongside the legacy token.
- Browser tests exercise modular reads, bridge transfers, and permissionless status.
- A browser minimal-profile deployment is compared against Forge bytecode parity.

**Edges and seam**

- Touches the e2e fixture and specs.
- Seam: the running dashboard against Anvil; leaves unit tests alone.

**Run**

- `npm run test:e2e`

**Unknowns**

- Test isolation between topologies. Stop if shared Anvil state cannot keep tests deterministic.

## 3. The workflow

1. Read this brief and restate the comparison task in one line.
2. Extend the e2e server with the modular profile deployment.
3. Add modular read, bridge, and permissionless-status specs.
4. Add the browser minimal deploy parity spec.
5. Run the full e2e suite.
6. Commit the completed Phase 5 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | dashboard pointed at modular core | authority and module status render | browser |
| 2 | cross-chain transfer in modular mode | bridge call confirmed | browser + Anvil |
| 3 | browser minimal modular deploy | runtime bytecode matches Forge artifact | browser + Anvil |
| 4 | legacy dashboard suite | still green | browser |
