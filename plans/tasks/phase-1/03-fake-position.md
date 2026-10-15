## 1. Where this task sits

- **Phase 1 — A core that can be managed by a module**, whose goal is a minimal core with a fake position module.
- **This task moves R-3 Passive position accounting** into a testable synchronous adapter.
- **Starts after**: the managed-balance seam exists. **Waits on**: deposit and withdrawal routing.

## 2. What the developer needs to know

**Read first**

- `src/Token.sol` — current token transfers and reserve ownership.
- `test/mocks/MockUnderlying.sol` — mock ERC-20 behavior used by Forge tests.
- `test/Token.t.sol` — expected underlying balance and exchange-rate checks.

**Settled**

- The fake adapter represents one underlying asset.
- The adapter receives assets from the core and returns assets to the core.
- Yield and loss are test controls, not production accounting.

**Edges and seam**

- Touches test support and the position interface.
- Seam: synchronous position deposit, withdrawal, and valuation; leaves EIP-4626 semantics for Phase 2.

**Run**

- `forge fmt --check`
- `forge test --match-contract ModularTokenCoreTest`

**Unknowns**

- A fake loss can make the core insolvent. Stop if tests do not distinguish a lower share value from an invalid withdrawal.

## 3. The workflow

1. Read this brief and restate the fake-adapter task in one line.
2. Implement a mock position with explicit underlying ownership.
3. Add controlled yield and loss state for tests.
4. Implement synchronous deposit and withdrawal behavior.
5. Connect the adapter to the modular core test fixture.
6. Run formatting and focused tests.
7. Commit the completed Phase 1 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | deposit idle asset into position | position owns the asset | position interface |
| 2 | add test yield | total assets rise | position valuation |
| 3 | apply test loss | total assets fall | position valuation |
| 4 | withdraw available position assets | core receives the requested amount | position interface |
