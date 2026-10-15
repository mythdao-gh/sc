## 1. Where this task sits

- **Phase 3 — Ownership becomes a bootstrap step**, whose goal is a module-managed core after renunciation.
- **This task moves R-2 Permissionless module-managed mode** into the one-way module-set freeze.
- **Starts after**: the authority seam exists. **Waits on**: the renunciation flow.

## 2. What the developer needs to know

**Read first**

- `src/core/ModularTokenCore.sol` — module and position registration paths to freeze.
- `plans/modular-token.md` — Phase 3 tasks and the premature-freeze hard part.

**Settled**

- `finalizeModuleSet()` is one-way and authority-gated.
- Finalization health-checks every registered position module before freezing.
- After finalization, module and position registration revert; margins and fee recipient stay authority-tunable.
- Authority rotation stays possible after finalization; only the module set is frozen.

**Edges and seam**

- Touches the core registry and finalization state.
- Seam: the core's registration functions; leaves module internals alone.

**Run**

- `forge fmt --check`
- `forge test --match-contract 'ModularTokenAuthority'`

**Unknowns**

- Health checks must not brick on a paused vault. Stop if a legitimate paused state cannot finalize by design.

## 3. The workflow

1. Read this brief and restate the finalization task in one line.
2. Track registered position modules in an iterable list.
3. Add the finalized flag, event, and health check.
4. Gate registration behind the not-finalized state.
5. Add tests for freeze behavior, double finalize, and unhealthy modules.
6. Run formatting and focused tests.
7. Commit the completed Phase 3 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | finalize with healthy modules | flag set, event emitted | core finalize |
| 2 | register after finalize | reverts | core registry |
| 3 | finalize twice | reverts | core finalize |
| 4 | finalize with a reverting position module | reverts | core finalize |
| 5 | margin change after finalize | succeeds for authority | core margin |
