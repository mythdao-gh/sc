## 1. Where this task sits

- **Phase 2 — A vault position that pays out immediately**, whose goal is a compliant EIP-4626 vault holding reserves with synchronous withdrawals.
- **This task moves R-4 EIP-4626 vault support** into atomic output verification.
- **Starts after**: the adapter and limit checks exist. **Waits on**: the mock vault's failure modes.

## 2. What the developer needs to know

**Read first**

- `src/core/ModularTokenCore.sol` — withdrawal shortfall sourcing and recipient delta checks.
- `src/modules/ERC4626PositionModule.sol` — share-delta measurement around vault calls.
- `test/mocks/ShortTransferToken.sol` — the existing short-transfer detection pattern.

**Settled**

- Deposit verifies the adapter share balance delta equals the returned shares.
- Withdraw verifies the burned share delta equals the returned shares.
- The core keeps its asset delta check; the adapter never replaces it.

**Edges and seam**

- Touches adapter mutation methods only.
- Seam: adapter share accounting; leaves ERC-20 transfer behavior to the core and mocks.

**Run**

- `forge fmt --check`
- `forge test --match-contract ERC4626PositionModuleTest`

**Unknowns**

- Rebased share tokens could break delta equality. Stop if a plausible vault share rebases.

## 3. The workflow

1. Read this brief and restate the delta task in one line.
2. Measure share deltas around deposit and withdraw.
3. Revert on any mismatch between returned and measured shares.
4. Add tests with a vault that misreports share outcomes.
5. Run formatting and focused tests.
6. Commit the completed Phase 2 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | vault returns shares that were not minted | deposit reverts | adapter deposit |
| 2 | vault burns fewer shares than returned | withdraw reverts | adapter withdraw |
| 3 | honest vault round trip | exact deltas succeed | adapter both methods |
