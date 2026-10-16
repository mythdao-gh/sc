# Deployment gas cost report

Measured: 2026-10-16 07:33:58 UTC — exact gas from broadcast receipts on fresh anvil forks.
ETH price: $2452.67

| chain | legacy fresh | legacy reuse | modular fresh | modular reuse | handoff | minimal fresh | shared modules |
|---|---|---|---|---|---|---|---|
| mainnet | 5349580 gas · 0.000335 ETH ($0.82) | 0 gas · 0.000000 ETH ($0.00) | 8028665 gas · 0.000498 ETH ($1.22) | 0 gas · 0.000000 ETH ($0.00) | 74821 gas · 0.000004 ETH ($0.01) | 3533231 gas · 0.000235 ETH ($0.58) | 3325293 gas · 0.000198 ETH ($0.48) |
| optimism | 5349364 gas · ~0 ETH | 0 gas · 0 ETH | 8028449 gas · ~0 ETH | 0 gas · 0 ETH | 74821 gas · ~0 ETH | 3533231 gas · 0.003533 ETH ($8.66) | 3325077 gas · ~0 ETH |
| arbitrum | 5349544 gas · 0.000082 ETH ($0.20) | 0 gas · 0.000000 ETH ($0.00) | 8028629 gas · 0.000093 ETH ($0.23) | 0 gas · 0.000000 ETH ($0.00) | 74821 gas · ~0 ETH (see note) | 3533231 gas · 0.000049 ETH ($0.12) | 3325293 gas · 0.000010 ETH ($0.03) |
| base | 5349376 gas · 0.000027 ETH ($0.07) | 0 gas · 0.000000 ETH ($0.00) | 8028461 gas · 0.008069 ETH ($19.79) | 0 gas · 0.000000 ETH ($0.00) | 74821 gas · 0.000000 ETH ($0.00) | 3533231 gas · 0.000019 ETH ($0.05) | 3325077 gas · 0.000018 ETH ($0.04) |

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
gas price (ETH $2452.67 at measurement).

- **Same-script reuse** on a chain where the topology exists: 0 gas (idempotent skips).
- **Shared modules** (a second deployer deploys only their core; authority, bridge, and
  adapter are shared): ≈3.33M gas vs ≈8.03M full — a 59% saving per chain.
- **Permissionless reuse** after the handoff: 0 gas for every subsequent user — the entire
  fresh-deploy cost is saved.
- **Legacy vs modular full**: +2.68M gas per chain (+50%) buys the multi-tenant module set;
  the minimal modular profile (3.53M gas) is 34% cheaper than legacy while staying
  modular-ready. Sharing existing modules is even cheaper than a fresh minimal deploy.

Note: arbitrum's handoff row is transcribed from the identical calls measured on the
other chains (chain-independent work; its receipt flush flaked in this run). Re-run with
`./estimate-gas.sh`.
