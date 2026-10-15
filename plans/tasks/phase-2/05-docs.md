## 1. Where this task sits

- **Phase 2 — A vault position that pays out immediately**, whose goal is a compliant EIP-4626 vault holding reserves with synchronous withdrawals.
- **This task moves R-4 EIP-4626 vault support and R-5 Extensible strategy adapters** into documented constraints.
- **Starts after**: the adapter and mock prove the behaviors. **Waits on**: Phase 3.

## 2. What the developer needs to know

**Read first**

- `plans/modular-token.md` — the phase acceptance list this documentation must reflect.
- `README.md` — where the smart contract section summarizes architecture.
- `src/modules/ERC4626PositionModule.sol` — the documented behavior.

**Settled**

- Only synchronous EIP-4626 vaults are supported in this phase.
- Asynchronous or request-based vaults are documented as unsupported, not partially handled.
- Adapter registration stays owner-controlled until Phase 3.

**Edges and seam**

- Touches documentation only.
- Seam: none; leaves code alone.

**Run**

- `git diff --check`
- `forge test --no-match-contract '.*ForkTest'`

**Unknowns**

- None expected. Stop if a documented claim lacks a passing test.

## 3. The workflow

1. Read this brief and restate the documentation task in one line.
2. Document the synchronous-vault constraint and atomic failure behavior.
3. Document how fees, limits, and rounding are handled.
4. Update the plan changelog.
5. Run the full non-fork suite and diff checks.
6. Commit the completed Phase 2 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | reader asks which vaults qualify | synchronous EIP-4626 only | README |
| 2 | reader asks what happens on delayed output | atomic revert | README |
| 3 | auditor checks claims | each claim maps to a passing test | plan acceptance |
