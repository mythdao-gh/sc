## 1. Where this task sits

- **Phase 3 — Ownership becomes a bootstrap step**, whose goal is a module-managed core after renunciation.
- **This task moves R-2 Permissionless module-managed mode** into adversarial coverage.
- **Starts after**: renunciation works. **Waits on**: the documentation update.

## 2. What the developer needs to know

**Read first**

- `test/core/ModularTokenCore.t.sol` — the existing access-control test style.
- `test/core/ModularTokenCore.invariant.t.sol` — the handler to extend with authority stability.
- `src/core/ModularTokenCore.sol` — every authority-gated selector.

**Settled**

- Arbitrary callers get fuzzed against every authority-gated selector.
- The invariant suite asserts the authority address never changes without an authorized call.
- Module operations keep working in permissionless mode; that is the point of the mode.

**Edges and seam**

- Touches tests only.
- Seam: the public modular core surface; leaves implementation alone.

**Run**

- `forge fmt --check`
- `forge test --match-contract 'ModularToken'`

**Unknowns**

- Selector fuzzing may miss a function added later. The invariant on authority stability is the backstop.

## 3. The workflow

1. Read this brief and restate the proof task in one line.
2. Fuzz arbitrary callers against every authority-gated function in both modes.
3. Add authority-stability to the modular invariant suite.
4. Add the finalize-plus-renounce integration test from unrelated accounts.
5. Run formatting and the full non-fork suite.
6. Commit the completed Phase 3 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | random caller calls admin op in bootstrap mode | reverts | core authority |
| 2 | random caller calls admin op after renunciation | reverts | core authority |
| 3 | full handoff from unrelated accounts | ownerless operation works | integration |
| 4 | randomized operation sequences | authority address is stable | invariant |
