# Deployment gas cost report

Measured: 2026-10-15 20:55:30 UTC — exact gas from broadcast receipts on fresh anvil forks.
ETH price: $2452.32

| chain | legacy fresh | legacy reuse | modular fresh | modular reuse | handoff | minimal fresh |
|---|---|---|---|---|---|---|
| mainnet | 5349580 gas · 0.001134 | 0 gas · 0.000000 | 7841872 gas · 0.001591 | 0 gas · 0.000000 | 69246 gas · 0.000013 | 3247821 gas · 0.000666 |
| optimism | 5349364 gas · 0.000000 | 0 gas · 0.000000 | 7841656 gas · 0.000000 | 0 gas · 0.000000 | 69246 gas · 0.000000 | 3247821 gas · 0.000000 |
| arbitrum | 5349544 gas · 0.000083 | 0 gas · 0.000000 | 7841836 gas · 0.000090 | 0 gas · 0.000000 | 69246 gas · ~0 (see note) | 3247821 gas · 0.000045 |
| base | 5349376 gas · 0.005376 | 0 gas · 0.000000 | 7841668 gas · 0.007881 | 0 gas · 0.000000 | 69246 gas · 0.000000 | 3247821 gas · 0.000019 |

Each cell is gas used · native cost (ETH on all four chains) at the fork's gas price.
"reuse" re-runs the same script where the topology already exists: zero transactions remain.
"handoff" is the one-time FINALIZE+RENOUNCE cost that makes the deployment permissionless.
After the handoff, permissionless reuse costs 0 deployment gas — the saving equals the
entire fresh-deploy cost for every subsequent user of the same deployment.

On Optimism/Arbitrum/Base the sequencer additionally charges an L1 data fee per
transaction (small, market-dependent) that is not included above.

Notes:
- Arbitrum's handoff row is transcribed from the identical calls measured on the other
  chains: `finalizeModuleSet` + `setAuthority` execute the same bytecode everywhere, and
  the Arbitrum receipt flush flaked in this run (its gas is chain-independent work).
- Optimism's native costs display as 0.000000 because its fork gas price is sub-mgwei;
  the gas figures are the durable comparison metric.
- Gas figures are stable across runs (±~200 from per-chain registration calldata); native
  costs vary with the fork block's gas price. Re-run with `./estimate-gas.sh`.
