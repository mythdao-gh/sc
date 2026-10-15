## 1. Where this task sits

- **Phase 2 — A vault position that pays out immediately**, whose goal is a compliant EIP-4626 vault holding reserves with synchronous withdrawals.
- **This task moves R-4 EIP-4626 vault support** into limit and estimate handling.
- **Starts after**: the adapter exists. **Waits on**: delta measurement and the mock vault.

## 2. What the developer needs to know

**Read first**

- [EIP-4626](https://eips.ethereum.org/EIPS/eip-4626) — preview methods are estimates; max methods are limits.
- `src/modules/ERC4626PositionModule.sol` — where previews and limits are consumed.
- `src/core/ModularTokenCore.sol` — the balance-delta check that remains the real guarantee.

**Settled**

- Previews plan, never guarantee; only measured balance deltas authorize success.
- `maxDeposit` and `maxWithdraw` are checked before mutating calls.
- A vault that violates exact-output expectations must revert the whole core withdrawal.

**Edges and seam**

- Touches adapter limit checks and error paths.
- Seam: the adapter's view-call usage of the vault; leaves core accounting alone.

**Run**

- `forge fmt --check`
- `forge test --match-contract ERC4626PositionModuleTest`

**Unknowns**

- Some vaults report stale max values. Stop if a stale limit cannot be surfaced as a clean revert.

## 3. The workflow

1. Read this brief and restate the limits task in one line.
2. Add `maxDeposit` enforcement with a clear error.
3. Add `maxWithdraw` enforcement with a clear error.
4. Keep preview usage out of success conditions.
5. Add tests where limits block and where previews disagree with outcomes.
6. Run formatting and focused tests.
7. Commit the completed Phase 2 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | deposit above vault maxDeposit | revert before transfer | adapter deposit |
| 2 | withdraw above vault maxWithdraw | revert before share burn | adapter withdraw |
| 3 | preview disagrees with executed shares | measured delta wins | adapter deposit |
