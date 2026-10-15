## 1. Where this task sits

- **Phase 5 — Deploy and use both topologies**, whose goal is minimal or full modular deployment usable from the dashboard.
- **This task moves R-7 Deployment, UI, and compatibility path** into migration and safety documentation.
- **Starts after**: all other Phase 5 tasks. **Waits on**: nothing.

## 2. What the developer needs to know

**Read first**

- `README.md` — deployment and dashboard sections.
- `plans/modular-token.md` — the acceptance list and changelog.
- `script/DeployModular.s.sol` — the documented deployment path.

**Settled**

- Legacy deployments are documented as immutable and supported, never upgraded in place.
- The modular deployment command, salts, and finalize/renounce flags are documented.
- The plan's acceptance list is checked against reality and the changelog closed.

**Edges and seam**

- Touches documentation only.
- Seam: none; leaves code alone.

**Run**

- `git diff --check`
- `forge test` and `npm run test:e2e`

**Unknowns**

- None expected. Stop if a documented claim lacks a passing test.

## 3. The workflow

1. Read this brief and restate the documentation task in one line.
2. Document both topologies and the migration posture.
3. Document the modular deploy command, salts, and handoff flags.
4. Update the plan changelog with the phase result.
5. Run the full suites and diff checks.
6. Commit the completed Phase 5 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | reader deploys the full modular profile | documented command works | README |
| 2 | reader asks about old deployments | immutable and supported | README |
| 3 | auditor checks the plan | every acceptance item maps to a test | plan |
