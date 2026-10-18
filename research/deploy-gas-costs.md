# Deployment gas cost report

Measured: 2026-10-18 15:06:50 UTC — exact gas from broadcast receipts on fresh anvil forks.
ETH price: $2452.67

| chain | legacy fresh | legacy reuse | modular fresh | modular reuse | handoff | minimal fresh | shared modules |
|---|---|---|---|---|---|---|---|
| mainnet | 6867969 gas · 0.000509 ETH ($1.25) | 0 gas · 0.000000 ETH ($0.00) | 9853178 gas · 0.000727 ETH ($1.78) | 0 gas · 0.000000 ETH ($0.00) | 87652 gas · 0.000006 ETH ($0.01) | 5340514 gas · 0.000376 ETH ($0.92) | 5126337 gas · 0.000317 ETH ($0.78) |
| optimism | 6867537 gas · 0.000000 ETH ($0.00) | 0 gas · 0.000000 ETH ($0.00) | 9852962 gas · 0.009853 ETH ($24.17) | 0 gas · 0.000000 ETH ($0.00) | 87652 gas · 0.000000 ETH ($0.00) | 5340514 gas · 0.005341 ETH ($13.10) | 5126121 gas · 0.000000 ETH ($0.00) |
| arbitrum | 6867933 gas · 0.000096 ETH ($0.24) | 0 gas · 0.000000 ETH ($0.00) | 9853142 gas · 0.000105 ETH ($0.26) | 0 gas · 0.000000 ETH ($0.00) | 87652 gas · 0.000000 ETH ($0.00) | 5340514 gas · 0.000066 ETH ($0.16) | 5126337 gas · 0.000014 ETH ($0.03) |
| base | 6867549 gas · 0.006902 ETH ($16.93) | 0 gas · 0.000000 ETH ($0.00) | 9852974 gas · 0.009902 ETH ($24.29) | 0 gas · 0.000000 ETH ($0.00) | 87652 gas · 0.000000 ETH ($0.00) | 5340514 gas · 0.005367 ETH ($13.16) | 5126121 gas · 0.000028 ETH ($0.07) |

| TOTAL (all chains) | 27470988 gas · 0.007507 ETH ($18.41) | 0 gas · 0.000000 ETH ($0.00) | 39412256 gas · 0.020587 ETH ($50.49) | 0 gas · 0.000000 ETH ($0.00) | 350608 gas · 0.000006 ETH ($0.01) | 21362056 gas · 0.011150 ETH ($27.35) | 20504916 gas · 0.000359 ETH ($0.88) |

Each cell is gas used · native cost (ETH on all four chains) · USD at the measured ETH price.
"reuse" re-runs the same script where the topology already exists: zero transactions remain.
"shared modules" is a second deployer deploying ONLY their core: the authority,
bridge, and adapter are shared with the existing deployment (ADAPTER_ADDRESS + BRIDGE_ADDRESS).
"handoff" is the one-time FINALIZE+RENOUNCE cost that makes the deployment permissionless.
After the handoff, permissionless reuse costs 0 deployment gas — the saving equals the
entire fresh-deploy cost for every subsequent user of the same deployment.

On Optimism/Arbitrum/Base the sequencer additionally charges an L1 data fee per
transaction (small, market-dependent) that is not included above.
