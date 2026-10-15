## 1. Where this task sits

- **Phase 1 — A core that can be managed by a module**, whose goal is a minimal core with a fake position module.
- **This task moves R-3 Passive position accounting** into one managed-balance calculation.
- **Starts after**: R-1 Smaller core with a capability seam has its interface. **Waits on**: the fake position adapter.

## 2. What the developer needs to know

**Read first**

- `src/Token.sol` — current reserve calculation uses only the core's idle asset balance.
- `test/Token.t.sol` — pre-deposit and pre-burn exchange-rate expectations.
- `test/Token.invariant.t.sol` — supply conservation under mixed calls.

**Settled**

- Managed assets equal idle balance plus one registered position value for an asset.
- Position valuation is denominated in the underlying asset.
- The core must not count the same asset position twice.

**Edges and seam**

- Touches reserve valuation and position registration in the modular core.
- Seam: the position module's `totalAssets` interface; leaves vault-specific behavior alone.

**Run**

- `forge fmt --check`
- `forge test --match-contract ModularTokenCoreTest`

**Unknowns**

- Whether an adapter can hold idle underlying as well as a position. Stop if the ownership convention cannot be made unambiguous.

## 3. The workflow

1. Read this brief and restate the managed-balance task in one line.
2. Add one position-module slot per underlying asset.
3. Validate the module asset and capability when registering it.
4. Calculate managed assets from idle balance and the position value.
5. Add tests for no position, yield, loss, and duplicate registration.
6. Run formatting and focused tests.
7. Commit the completed Phase 1 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | asset without a position | idle balance is returned | managed-balance interface |
| 2 | asset with a position earning yield | idle plus yield is returned | position module |
| 3 | asset position reports a loss | lower managed value is returned | position module |
| 4 | second position for the same asset | registration reverts | position registry |
