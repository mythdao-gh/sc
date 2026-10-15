## 1. Where this task sits

- **Phase 2 — A vault position that pays out immediately**, whose goal is a compliant EIP-4626 vault holding reserves with synchronous withdrawals.
- **This task moves R-4 EIP-4626 vault support and R-5 Extensible strategy adapters** into test coverage of real vault behaviors.
- **Starts after**: the adapter exists. **Waits on**: the integration proof tests.

## 2. What the developer needs to know

**Read first**

- `lib/openzeppelin-contracts/contracts/token/ERC20/extensions/ERC4626.sol` — the base vault to extend.
- `src/modules/ERC4626PositionModule.sol` — the adapter behaviors under test.
- `test/core/ModularTokenCore.t.sol` — the fixture pattern for core plus adapter tests.

**Settled**

- The mock covers fees charged in shares, deposit caps, liquidity limits, yield, loss, rounding, and an asynchronous mode.
- Asynchronous mode means withdraw burns shares but sends no assets; the core must revert atomically.
- Yield and loss change the exchange rate through the adapter's reported value.

**Edges and seam**

- Touches test mocks and integration tests only.
- Seam: EIP-4626 methods; leaves production adapters for later work.

**Run**

- `forge fmt --check`
- `forge test --match-contract ERC4626PositionModuleTest`

**Unknowns**

- Loss simulation can make the vault insolvent mid-test. Stop if a loss path cannot keep expectations independent of implementation.

## 3. The workflow

1. Read this brief and restate the mock-vault task in one line.
2. Extend the OpenZeppelin ERC4626 base with configurable fee, caps, and limits.
3. Add yield, loss, and asynchronous failure modes.
4. Wire the adapter into the modular core and run integration tests.
5. Cover fees, rounding, limits, yield, loss, and atomic failure.
6. Run formatting and focused tests.
7. Commit the completed Phase 2 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | yield lands in the vault | core managed assets rise | core `managedAssets` |
| 2 | share-fee withdraw | user receives exact assets, adapter burns fee-inclusive shares | core withdraw |
| 3 | liquidity limit below shortfall | core withdraw reverts | adapter withdraw |
| 4 | asynchronous withdraw | whole transaction reverts, nothing burns | core withdraw |
| 5 | vault loss | managed assets fall and oversized withdraw reverts | core withdraw |
| 6 | tiny rounding-heavy amounts | no value is created or lost silently | core deposit/withdraw |
