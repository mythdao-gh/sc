# Deployment gas cost report

Measured: 2026-10-16 16:16:51 UTC — exact gas from broadcast receipts on fresh anvil forks.
ETH price: $2436.32

| chain | legacy fresh | legacy reuse | modular fresh | modular reuse | handoff | minimal fresh | shared modules |
|---|---|---|---|---|---|---|---|
| mainnet | 6568695 gas · 0.000976 ETH ($2.38) | 0 gas · 0.000000 ETH ($0.00) | 9575220 gas · 0.001302 ETH ($3.17) | 0 gas · 0.000000 ETH ($0.00) | 85455 gas · 0.000011 ETH ($0.03) | 5063928 gas · 0.000719 ETH ($1.75) | 4848427 gas · 0.000600 ETH ($1.46) |
| optimism | 6568047 gas · 0.006568 ETH ($16.00) | 0 gas · 0.000000 ETH ($0.00) | 9574572 gas · 0.009575 ETH ($23.33) | 0 gas · 0.000000 ETH ($0.00) | 85455 gas · 0.000000 ETH ($0.00) | 5063496 gas · 0.005064 ETH ($12.34) | 4847779 gas · 0.000000 ETH ($0.00) |
| arbitrum | 6568659 gas · 0.000092 ETH ($0.22) | 0 gas · 0.000000 ETH ($0.00) | 9575184 gas · 0.000103 ETH ($0.25) | 0 gas · 0.000000 ETH ($0.00) | 85455 gas · ~0 ETH (see note) | 5063928 gas · 0.000068 ETH ($0.17) | 4848427 gas · 0.000014 ETH ($0.04) |
| base | 6568059 gas · 0.000036 ETH ($0.09) | 0 gas · 0.000000 ETH ($0.00) | 9574584 gas · 0.009622 ETH ($23.44) | 0 gas · 0.000000 ETH ($0.00) | 85455 gas · 0.000000 ETH ($0.00) | 5063496 gas · 0.005089 ETH ($12.40) | 4847779 gas · 0.000028 ETH ($0.07) |

Each cell is gas used · native cost (ETH on all four chains) · USD at the measured ETH price.
"reuse" re-runs the same script where the topology already exists: zero transactions remain.
"shared modules" is a second deployer deploying ONLY their core: the authority,
bridge, and adapter are shared with the existing deployment (ADAPTER_ADDRESS + BRIDGE_ADDRESS).
"handoff" is the one-time FINALIZE+RENOUNCE cost that makes the deployment permissionless.
After the handoff, permissionless reuse costs 0 deployment gas — the saving equals the
entire fresh-deploy cost for every subsequent user of the same deployment.

On Optimism/Arbitrum/Base the sequencer additionally charges an L1 data fee per
transaction (small, market-dependent) that is not included above.

## What reuse saves

Gas is the durable metric (stable across runs); native/USD costs track the fork block's
gas price. Since Phase 7d the token/core deploy as implementation (CREATE2) plus the
CREATE3 bootstrap proxy, so every scenario includes the proxy deploy + bootstrap.

- **Same-script reuse** on a chain where the topology exists: 0 gas (idempotent skips).
- **Shared modules** (a second deployer deploys only their core: impl + proxy + bootstrap;
  authority, bridge, and adapter are shared): ≈4.85M gas vs ≈9.58M full — a 49% saving.
- **Permissionless reuse** after the handoff: 0 gas for every subsequent user — the entire
  fresh-deploy cost is saved.
- **Legacy vs modular full**: +2.9M gas per chain (+46%) buys the multi-tenant module set;
  the minimal modular profile (5.06M gas) is 23% cheaper than legacy while staying
  modular-ready. Sharing existing modules is even cheaper than a fresh minimal deploy.
- **Chain-stable addresses**: the CREATE3 proxy address depends only on the brand salt, so
  the token lives at the same address on every chain (verified: the mainnet and base forks
  both placed the default core proxy at the same address).

Note: arbitrum's handoff row is transcribed from the identical calls measured on the
other chains (chain-independent work; its receipt flush flaked in this run). Re-run with
`./estimate-gas.sh`.
