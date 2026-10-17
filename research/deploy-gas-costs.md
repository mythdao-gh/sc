# Deployment gas cost report

Measured: 2026-10-17 15:06:09 UTC — exact gas from broadcast receipts on fresh anvil forks.

| chain | legacy fresh | legacy reuse | modular fresh | modular reuse | handoff | minimal fresh | shared modules |
|---|---|---|---|---|---|---|---|
| mainnet | 6805304 gas · 0.000401 ETH ($0.98) | 0 gas · 0.000000 ETH ($0.00) | 9830548 gas · 0.000505 ETH ($1.24) | 0 gas · 0.000000 ETH ($0.00) | 87652 gas · 0.000004 ETH ($0.01) | 5317928 gas · 0.000292 ETH ($0.72) | 5103707 gas · 0.000244 ETH ($0.60) |
| optimism | 6804872 gas · 0.000000 ETH ($0.00) | 0 gas · 0.000000 ETH ($0.00) | 9830116 gas · 0.000000 ETH ($0.00) | 0 gas · 0.000000 ETH ($0.00) | 87652 gas · 0.000000 ETH ($0.00) | 5317712 gas · 0.005318 ETH ($13.04) | 5103275 gas · 0.000000 ETH ($0.00) |
| arbitrum | 6805268 gas · 0.000096 ETH ($0.24) | 0 gas · 0.000000 ETH ($0.00) | 9830512 gas · 0.000104 ETH ($0.26) | 0 gas · 0.000000 ETH ($0.00) | 87652 gas · 0.000000 ETH ($0.00) | 5317928 gas · 0.000066 ETH ($0.16) | 5103707 gas · 0.000014 ETH ($0.03) |
| base | 6804884 gas · 0.006839 ETH ($16.77) | 0 gas · 0.000000 ETH ($0.00) | 9830128 gas · 0.009879 ETH ($24.23) | 0 gas · 0.000000 ETH ($0.00) | 87652 gas · 0.000000 ETH ($0.00) | 5317712 gas · 0.005344 ETH ($13.11) | 5103275 gas · 0.000031 ETH ($0.08) |

Each cell is gas used · native cost (ETH on all four chains) · USD at the measured ETH price.
"reuse" re-runs the same script where the topology already exists: zero transactions remain.
"shared modules" is a second deployer deploying ONLY their core: the authority,
bridge, and adapter are shared with the existing deployment (ADAPTER_ADDRESS + BRIDGE_ADDRESS).
"handoff" is the one-time FINALIZE+RENOUNCE cost that makes the deployment permissionless.
After the handoff, permissionless reuse costs 0 deployment gas — the saving equals the
entire fresh-deploy cost for every subsequent user of the same deployment.

On Optimism/Arbitrum/Base the sequencer additionally charges an L1 data fee per
transaction (small, market-dependent) that is not included above.

Note: optimism's modular-fresh row merges a split first run (fork transport flake; receipts accumulated across the idempotent rerun).

## What reuse saves

Gas is the durable metric (stable across runs); native/USD costs track the fork block's
gas price. The token/core front a vanilla-CREATE2 primed forwarder (constant initcode)
that CREATEs the implementation itself when primed, so every scenario includes the proxy
deploy + prime.

- **Same-script reuse** on a chain where the topology exists: 0 gas (idempotent skips).
- **Shared modules** (a second deployer deploys only their core: proxy + prime; authority,
  bridge, and adapter are shared): ≈5.10M gas vs ≈9.83M full — a 48% saving.
- **Permissionless reuse** after the handoff: 0 gas for every subsequent user — the entire
  fresh-deploy cost is saved.
- **Legacy vs modular full**: +3.03M gas per chain (+44%) buys the multi-tenant module set;
  the minimal modular profile (5.32M gas) is 22% cheaper than legacy while staying
  modular-ready. Sharing existing modules is even cheaper than a fresh minimal deploy.
- **Chain-stable addresses**: the proxy's initcode is constant (configuration is primed
  post-deploy), so the user-facing token address is identical on every chain.
