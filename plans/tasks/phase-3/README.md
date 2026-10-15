# Phase 3 task briefs

These briefs implement **Phase 3 — Ownership becomes a bootstrap step** from `plans/modular-token.md`, with the approved refinement: authority is itself a module seam (`IAuthorityModule`), so multisig, governance, and permissionless modes are adapters rather than special cases.

The five tasks are implemented as one phase batch and committed together:

1. Authority seam (`IAuthorityModule`, `OwnedAuthority`, `NullAuthority`)
2. Module-set finalization with health checks
3. Renunciation flow via `setAuthority`
4. Permissionless proofs and invariants
5. Documentation of the three authority modes
