# Deployment gas cost report

Measured: 2026-10-18 17:16:36 UTC — exact gas from broadcast receipts on fresh anvil forks.
ETH price: $2452.67

| chain | legacy fresh | legacy reuse | modular fresh | modular reuse | handoff | minimal fresh | shared modules |
|---|---|---|---|---|---|---|---|
| mainnet | 6867969 gas · 0.000484 ETH ($1.19) | 0 gas · 0.000000 ETH ($0.00) | 9837197 gas · 0.000587 ETH ($1.44) | 0 gas · 0.000000 ETH ($0.00) | 85630 gas · 0.000005 ETH ($0.01) | 5326577 gas · 0.000328 ETH ($0.80) | 5065636 gas · 0.000313 ETH ($0.77) |
| optimism | 6867537 gas · 0.006868 ETH ($16.84) | 0 gas · 0.000000 ETH ($0.00) | 9836981 gas · 0.009837 ETH ($24.13) | 0 gas · 0.000000 ETH ($0.00) | 85630 gas · 0.000000 ETH ($0.00) | 5326577 gas · 0.000000 ETH ($0.00) | 5065420 gas · 0.000000 ETH ($0.00) |
| arbitrum | 6867933 gas · 0.000096 ETH ($0.24) | 0 gas · 0.000000 ETH ($0.00) | 9837161 gas · 0.000105 ETH ($0.26) | 0 gas · 0.000000 ETH ($0.00) | 85630 gas · 0.000000 ETH ($0.00) | 5326577 gas · 0.000066 ETH ($0.16) | 5065636 gas · 0.000014 ETH ($0.03) |
| base | 6867549 gas · 0.000038 ETH ($0.09) | 0 gas · 0.000000 ETH ($0.00) | 9836993 gas · 0.009886 ETH ($24.25) | 0 gas · 0.000000 ETH ($0.00) | 85630 gas · 0.000000 ETH ($0.00) | 5326577 gas · 0.005353 ETH ($13.13) | 5065420 gas · 0.000027 ETH ($0.07) |

| TOTAL (all chains) | 27470988 gas · 0.007486 ETH ($18.36) | 0 gas · 0.000000 ETH ($0.00) | 39348332 gas · 0.020415 ETH ($50.07) | 0 gas · 0.000000 ETH ($0.00) | 342520 gas · 0.000005 ETH ($0.01) | 21306308 gas · 0.005747 ETH ($14.10) | 20262112 gas · 0.000354 ETH ($0.87) |

Each cell is gas used · native cost (ETH on all four chains) · USD at the measured ETH price.
"reuse" re-runs the same script where the topology already exists: zero transactions remain.
"shared modules" is a second deployer deploying ONLY their core: the authority,
bridge, and adapter are shared with the existing deployment (ADAPTER_ADDRESS + BRIDGE_ADDRESS).
"handoff" is the one-time FINALIZE+RENOUNCE cost that makes the deployment permissionless.
After the handoff, permissionless reuse costs 0 deployment gas — the saving equals the
entire fresh-deploy cost for every subsequent user of the same deployment.

On Optimism/Arbitrum/Base the sequencer additionally charges an L1 data fee per
transaction (small, market-dependent) that is not included above.
