## 1. Where this task sits

- **Phase 3 — Ownership becomes a bootstrap step**, whose goal is a module-managed core after renunciation.
- **This task moves R-2 Permissionless module-managed mode** into the irreversible handoff.
- **Starts after**: the authority seam and finalization exist. **Waits on**: the permissionless proofs.

## 2. What the developer needs to know

**Read first**

- `src/core/ModularTokenCore.sol` — the `setAuthority` path.
- `src/modules/NullAuthority.sol` — the renunciation target.
- `plans/modular-token.md` — R-2 acceptance items on irreversibility.

**Settled**

- Renunciation is `setAuthority(nullAuthority)`; it is irreversible because `NullAuthority` authorizes nothing.
- `setAuthority` requires the current authority and a contract address with code.
- The handoff emits an event that indexers and the dashboard can read.

**Edges and seam**

- Touches the core authority rotation path.
- Seam: `setAuthority`; leaves module capability checks alone.

**Run**

- `forge fmt --check`
- `forge test --match-contract 'ModularTokenAuthority'`

**Unknowns**

- An authority contract could brick itself. That is out of scope; the core only guarantees its own checks.

## 3. The workflow

1. Read this brief and restate the renunciation task in one line.
2. Add `setAuthority` with code-size validation and an event.
3. Prove rotation works from old authority to new.
4. Prove renunciation disables every authority-gated function forever.
5. Prove deposits, withdrawals, and module operations still work after renunciation.
6. Run formatting and focused tests.
7. Commit the completed Phase 3 batch.

## 4. The test cases

| Case | Input | Expected | Seam |
|---|---|---|---|
| 1 | rotate authority to a new contract | old authority loses power | `setAuthority` |
| 2 | renounce to NullAuthority | admin ops revert permanently | `setAuthority` |
| 3 | set authority to zero or an EOA | reverts | `setAuthority` |
| 4 | user deposit and withdraw after renunciation | succeeds | core user interface |
| 5 | module allocate after renunciation | succeeds | capability interface |
