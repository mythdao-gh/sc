## 1. Where this task sits

- **Phase 3 — Ownership becomes a bootstrap step**, whose goal is a module-managed core after renunciation.
- **This task moves R-2 Permissionless module-managed mode** into documented operation modes.
- **Starts after**: the proofs pass. **Waits on**: Phase 4.

## 2. What the developer needs to know

**Read first**

- `plans/modular-token.md` — R-2 approach and Phase 3 wording to update for the authority seam.
- `README.md` — the modular architecture section.
- `src/interfaces/IAuthorityModule.sol` — the documented contract.

**Settled**

- The plan and README describe three modes: owned (EOA or multisig), governance (custom module), permissionless (null module).
- The plan changelog records the design change from `Ownable` renunciation to authority modules.
- Irreversibility and the freeze-on-finalize semantics are documented with their tests.

**Edges and seam**

- Touches documentation only.
- Seam: none; leaves code alone.

**Run**

- `git diff --check`
- `forge test --no-match-contract '.*ForkTest'`

**Unknowns**

- None expected. Stop if a documented mode lacks a passing test.

## 3. The workflow

1. Read this brief and restate the documentation task in one line.
2. Update the plan's R-2 approach and Phase 3 tasks for the authority seam.
3. Document the three authority modes in the README.
4. Update the plan changelog.
5. Run the full non-fork suite and diff checks.
6. Commit the completed Phase 3 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | reader asks how multisig works | OwnedAuthority with a multisig owner | README |
| 2 | reader asks how governance plugs in | implement IAuthorityModule | README |
| 3 | auditor checks irreversibility | renunciation test passes | plan acceptance |
