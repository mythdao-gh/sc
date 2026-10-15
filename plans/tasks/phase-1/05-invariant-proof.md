## 1. Where this task sits

- **Phase 1 — A core that can be managed by a module**, whose goal is a minimal core with a fake position module.
- **This task moves R-1 Smaller core with a capability seam and R-3 Passive position accounting** into proof.
- **Starts after**: capability, valuation, adapter, and withdrawal routing are complete. **Waits on**: Phase 2.

## 2. What the developer needs to know

**Read first**

- `test/Token.invariant.t.sol` — existing handler and supply invariant style.
- `test/Token.symbolic.t.sol` — existing exchange-rate proof style.
- `foundry.toml` — required fuzz and invariant depth.
- `src/Token.sol` — legacy behavior that must remain untouched.

**Settled**

- Phase 1 does not change the legacy monolith.
- The modular core's supply equals tracked balances after successful operations.
- Position value changes exchange rates but does not mint shares by itself.

**Edges and seam**

- Touches modular unit, fuzz, and invariant coverage.
- Seam: the public modular core interface; leaves fork and browser tests for later phases.

**Run**

- `forge fmt --check`
- `forge test --match-contract ModularTokenCoreTest` and the modular invariant suite

**Unknowns**

- Handler actions may expose a reentrancy or rounding edge. Stop if an invariant failure cannot be reduced to one operation.

## 3. The workflow

1. Read this brief and restate the proof task in one line.
2. Add unit cases for module registration and balance-delta failures.
3. Add fuzz cases for deposits, withdrawals, yield, and losses.
4. Add an invariant handler for supply and tracked balances.
5. Run focused tests, then the full non-fork Forge suite.
6. Run formatting and inspect the diff for legacy changes.
7. Commit the completed Phase 1 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | randomized successful operations | supply equals tracked balances | modular core interface |
| 2 | randomized position yield or loss | exchange rate follows managed assets | position interface |
| 3 | unauthorized module operation | revert and unchanged state | capability interface |
| 4 | failed withdrawal balance check | no burn, transfer, or position loss | withdrawal interface |
