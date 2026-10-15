## 1. Where this task sits

- **Phase 1 — A core that can be managed by a module**, whose goal is a minimal core with a fake position module.
- **This task moves R-1 Smaller core with a capability seam** into a callable core/module interface.
- **Starts after**: the modular plan is accepted. **Waits on**: the managed-balance path and position adapter.

## 2. What the developer needs to know

**Read first**

- `src/Token.sol` — current ERC-20, ownership, margin, and withdrawal responsibilities.
- `foundry.toml` — compiler, remapping, and test settings.
- `test/Token.t.sol` — existing exchange-rate and access-control expectations.
- `test/Token.invariant.t.sol` — current supply invariant and actor model.

**Settled**

- New modular deployments must not depend on the legacy monolith.
- Modules use direct calls through narrow interfaces, not delegatecall.
- Capability registration is explicit and owner-controlled in Phase 1.

**Edges and seam**

- Touches the new modular core and its capability registry.
- Seam: the core/module interface; leaves bridge extraction and permissionless handoff alone.

**Run**

- `forge fmt --check`
- `forge test --match-contract ModularTokenCoreTest`

**Unknowns**

- The exact capability bits may expose missing future operations. Stop if a capability cannot be restricted to one responsibility.

## 3. The workflow

1. Read this brief and restate the capability-seam task in one line.
2. Define the position and module capability interfaces.
3. Add explicit module registration and capability checks to the modular core.
4. Add guarded module mint and burn entrypoints for the later bridge module.
5. Add rejection tests for unregistered and under-capable callers.
6. Run formatting and focused tests.
7. Commit the completed Phase 1 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | unregistered caller invokes module mint | revert | core/module interface |
| 2 | registered module lacks mint capability | revert | core/module interface |
| 3 | registered module has the required capability | operation succeeds | core/module interface |
| 4 | zero module or zero capability registration | revert | module registry |
