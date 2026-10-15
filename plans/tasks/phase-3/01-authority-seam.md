## 1. Where this task sits

- **Phase 3 — Ownership becomes a bootstrap step**, whose goal is a module-managed core after renunciation.
- **This task moves R-2 Permissionless module-managed mode** into a pluggable authority seam.
- **Starts after**: Phase 2. **Waits on**: module-set finalization and renunciation flow.

## 2. What the developer needs to know

**Read first**

- `src/core/ModularTokenCore.sol` — every place `onlyOwner` and `owner()` are used today.
- `src/interfaces/IModule.sol` — the capability convention the authority interface must not collide with.
- `plans/modular-token.md` — R-2 acceptance items.

**Settled**

- Authorization is a module seam: `IAuthorityModule.isAuthorized(caller, selector)`.
- Multisig support is an `OwnedAuthority` whose owner is the multisig address.
- Permissionless mode is a `NullAuthority` that authorizes nothing; there is no `address(0)` sentinel.
- Governance timelocks implement the same interface later; the core never learns their shape.

**Edges and seam**

- Touches the modular core's authorization path and adds authority modules.
- Seam: `IAuthorityModule`; leaves position and bridge capabilities unchanged.

**Run**

- `forge fmt --check`
- `forge test --match-contract 'ModularToken'`

**Unknowns**

- Selector-level authorization may surprise module writers. Stop if a needed operation cannot be expressed as one selector.

## 3. The workflow

1. Read this brief and restate the authority-seam task in one line.
2. Define `IAuthorityModule` with caller and selector.
3. Implement `OwnedAuthority` and `NullAuthority`.
4. Replace `Ownable` in the core with the authority check, including construction validation.
5. Move the initial supply and fee recipient off `owner()`.
6. Update existing modular tests to construct through `OwnedAuthority`.
7. Run formatting and the modular suites.
8. Commit the completed Phase 3 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | admin op from authority owner | succeeds | `IAuthorityModule` |
| 2 | admin op from arbitrary caller | reverts | `IAuthorityModule` |
| 3 | core constructed with EOA authority | reverts | core constructor |
| 4 | admin op under NullAuthority | always reverts | `NullAuthority` |
