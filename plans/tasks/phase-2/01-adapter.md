## 1. Where this task sits

- **Phase 2 — A vault position that pays out immediately**, whose goal is a compliant EIP-4626 vault holding reserves with synchronous withdrawals.
- **This task moves R-4 EIP-4626 vault support** into the position adapter.
- **Starts after**: Phase 1 capability seam and `IPositionModule` exist. **Waits on**: nothing else in the phase.

## 2. What the developer needs to know

**Read first**

- `src/interfaces/IPositionModule.sol` — the adapter seam this module must satisfy.
- `src/core/ModularTokenCore.sol` — how `allocate` and withdrawal shortfall sourcing call the adapter.
- `lib/openzeppelin-contracts/contracts/interfaces/IERC4626.sol` — the vault interface to bind.
- `src/modules/MockPositionModule.sol` — the capability declaration convention.

**Settled**

- The adapter is synchronous-only; asynchronous vaults are rejected by behavior, not configuration.
- The core owns the final balance-delta check; the adapter still verifies its own share deltas.
- The adapter binds exactly one vault and one underlying asset.

**Edges and seam**

- Touches the new EIP-4626 adapter module only.
- Seam: `IPositionModule`; leaves the core and the legacy monolith alone.

**Run**

- `forge fmt --check`
- `forge test --match-contract ERC4626PositionModuleTest`

**Unknowns**

- Vault `previewRedeem` may revert when redeeming would revert. Stop if a total-assets fallback cannot stay conservative.

## 3. The workflow

1. Read this brief and restate the adapter task in one line.
2. Implement the adapter against `IERC4626` with one vault and one asset.
3. Declare `POSITION_MANAGER` capability and validate the vault asset at construction.
4. Implement deposit with limit checks, exact allowance, and share-delta verification.
5. Implement withdraw with limit checks and share-delta verification.
6. Implement `totalAssets` from redeemable value with a conservative fallback.
7. Run formatting and focused tests.
8. Commit the completed Phase 2 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | vault asset differs from adapter asset | construction reverts | adapter constructor |
| 2 | valid deposit through core allocate | adapter holds shares | `IPositionModule.deposit` |
| 3 | withdraw within limits | receiver gets exact assets | `IPositionModule.withdraw` |
| 4 | zero deposit or withdraw | revert | adapter entrypoints |
