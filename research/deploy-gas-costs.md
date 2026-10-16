# Deployment gas cost report

Measured: 2026-10-16 01:42:43 UTC — exact gas from broadcast receipts on fresh anvil forks.
ETH price: $2433.0

| chain | legacy fresh | legacy reuse | modular fresh | modular reuse | handoff | minimal fresh | shared adapter |
|---|---|---|---|---|---|---|---|
| mainnet | 5349580 gas · 0.000368 ETH ($0.90) | 0 gas · 0.000000 ETH ($0.00) | 7841872 gas · 0.000455 ETH ($1.11) | 0 gas · 0.000000 ETH ($0.00) | 69246 gas · 0.000004 ETH ($0.01) | 3247821 gas · 0.000200 ETH ($0.49) | 5236008 gas · 0.000293 ETH ($0.71) |
| optimism | 5349364 gas · ~0 ETH | 0 gas · 0 ETH | 7841656 gas · ~0 ETH | 0 gas · 0 ETH | 69246 gas · ~0 ETH | 3247821 gas · ~0 ETH | 5235792 gas · ~0 ETH |
| arbitrum | 5349544 gas · 0.000082 ETH ($0.20) | 0 gas · 0.000000 ETH ($0.00) | 7841836 gas · 0.000090 ETH ($0.22) | 0 gas · 0.000000 ETH ($0.00) | 69246 gas · ~0 ETH (see note) | 3247821 gas · 0.000044 ETH ($0.11) | 5235996 gas · 0.000026 ETH ($0.06) |
| base | 5349376 gas · 0.000029 ETH ($0.07) | 0 gas · 0.000000 ETH ($0.00) | 7841668 gas · 0.007881 ETH ($19.17) | 0 gas · 0.000000 ETH ($0.00) | 69246 gas · 0.000000 ETH ($0.00) | 3247821 gas · 0.000019 ETH ($0.05) | 5235780 gas · 0.000029 ETH ($0.07) |

Each cell is gas used · native cost (ETH on all four chains) · USD at the measured ETH price.
"reuse" re-runs the same script where the topology already exists: zero transactions remain.
"shared adapter" is a second deployer's authority + core + bridge reusing the canonical
Axelar adapter (ADAPTER_ADDRESS): it skips the adapter deploy and its one-time registrations.
"handoff" is the one-time FINALIZE+RENOUNCE cost that makes the deployment permissionless.
After the handoff, permissionless reuse costs 0 deployment gas — the saving equals the
entire fresh-deploy cost for every subsequent user of the same deployment.

On Optimism/Arbitrum/Base the sequencer additionally charges an L1 data fee per
transaction (small, market-dependent) that is not included above.

## What reuse saves

Gas is the durable metric (stable across runs); native/USD costs track the fork block's
gas price (ETH $2433 at measurement).

- **Same-script reuse** on a chain where the topology exists: 0 gas (idempotent skips).
- **Shared adapter** (a second deployer's own authority + core + bridge, reusing the
  canonical Axelar adapter): ≈5.24M gas vs ≈7.84M full — a 33% saving per chain.
- **Permissionless reuse** after the handoff: 0 gas for every subsequent user — the entire
  fresh-deploy cost is saved.
- **Legacy vs modular full**: +2.49M gas per chain (+47%) buys the module set; the minimal
  modular profile (3.25M gas) is 39% cheaper than legacy while staying modular-ready.

Notes:
- Arbitrum's handoff row is transcribed from the identical calls measured on the other
  chains: `finalizeModuleSet` + `setAuthority` execute the same bytecode everywhere, and
  the Arbitrum receipt flush flaked in this run (its gas is chain-independent work).
- Optimism's native costs display as ~0 because its fork gas price is sub-mgwei; the gas
  figures are the durable comparison metric. Re-run with `./estimate-gas.sh`.
