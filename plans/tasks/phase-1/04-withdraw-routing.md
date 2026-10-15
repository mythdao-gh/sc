## 1. Where this task sits

- **Phase 1 — A core that can be managed by a module**, whose goal is a minimal core with a fake position module.
- **This task moves R-3 Passive position accounting** into deposit and withdrawal behavior.
- **Starts after**: the fake position adapter exists. **Waits on**: the phase invariant proof.

## 2. What the developer needs to know

**Read first**

- `src/Token.sol` — current deposit, misspelled withdrawal, and approval withdrawal behavior.
- `test/Token.t.sol` — pre-deposit and pre-burn exchange-rate literals.
- `test/mocks/MockUnderlying.sol` — transfer behavior for balance-delta checks.

**Settled**

- Exchange rates use managed assets before the operation changes supply or reserves.
- A withdrawal must make the expected underlying balance available in the same transaction.
- The legacy misspelling is not copied into the new canonical interface.

**Edges and seam**

- Touches modular deposit, withdraw, and position liquidity sourcing.
- Seam: the core's user-facing deposit and withdraw interface; leaves bridge behavior alone.

**Run**

- `forge fmt --check`
- `forge test --match-contract ModularTokenCoreTest`

**Unknowns**

- Fee-on-transfer assets may make exact amounts impossible. Stop if the balance-delta rule is not explicit.

## 3. The workflow

1. Read this brief and restate the withdrawal-routing task in one line.
2. Add modular deposit using the pre-operation managed balance.
3. Source a shortfall from the registered position before burning shares.
4. Transfer the expected amount and verify the recipient balance delta.
5. Add the approval withdrawal path with the same liquidity guarantee.
6. Run focused tests for idle, positioned, yield, and insufficient cases.
7. Commit the completed Phase 1 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | deposit against idle reserves | pre-operation shares are minted | core deposit interface |
| 2 | withdraw with enough idle assets | recipient gains expected assets | core withdraw interface |
| 3 | withdraw with idle shortfall and position liquidity | position supplies the shortfall | position interface |
| 4 | withdraw with insufficient total assets | entire transaction reverts | core withdraw interface |
| 5 | transfer returns less than expected | entire transaction reverts | asset balance delta |
