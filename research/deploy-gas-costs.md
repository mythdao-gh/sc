# Deployment gas cost report

Measured: 2026-10-21 18:11:29 UTC — exact gas from broadcast receipts on fresh anvil forks.
ETH price: $2452.67

| chain | legacy fresh | legacy reuse | modular fresh | modular reuse | handoff | minimal fresh | shared modules |
|---|---|---|---|---|---|---|---|
| mainnet | 7059115 gas · 0.001000 ETH ($2.45) | 0 gas · 0.000000 ETH ($0.00) | 10028299 gas · 0.001447 ETH ($3.55) | 0 gas · 0.000000 ETH ($0.00) | 85674 gas · 0.000011 ETH ($0.03) | 5517613 gas · 0.000631 ETH ($1.55) | 5256738 gas · 0.000681 ETH ($1.67) |
| optimism | 7058683 gas · 0.007059 ETH ($17.31) | 0 gas · 0.000000 ETH ($0.00) | 10028083 gas · 0.000000 ETH ($0.00) | 0 gas · 0.000000 ETH ($0.00) | 85674 gas · 0.000000 ETH ($0.00) | 5517613 gas · 0.000000 ETH ($0.00) | 5256522 gas · 0.000000 ETH ($0.00) |
| arbitrum | 7059079 gas · 0.000100 ETH ($0.25) | 0 gas · 0.000000 ETH ($0.00) | 10028263 gas · 0.000108 ETH ($0.26) | 0 gas · 0.000000 ETH ($0.00) | 85674 gas · 0.000000 ETH ($0.00) | 5517613 gas · 0.000069 ETH ($0.17) | 5256738 gas · 0.000014 ETH ($0.04) |
| base | 7058695 gas · 0.000037 ETH ($0.09) | 0 gas · 0.000000 ETH ($0.00) | 10028095 gas · 0.000054 ETH ($0.13) | 0 gas · 0.000000 ETH ($0.00) | 85674 gas · 0.000000 ETH ($0.00) | 5517613 gas · 0.005545 ETH ($13.60) | 5256522 gas · 0.000032 ETH ($0.08) |

| TOTAL (all chains) | 28235572 gas · 0.008196 ETH ($20.10) | 0 gas · 0.000000 ETH ($0.00) | 40112740 gas · 0.001609 ETH ($3.95) | 0 gas · 0.000000 ETH ($0.00) | 342696 gas · 0.000011 ETH ($0.03) | 22070452 gas · 0.006245 ETH ($15.32) | 21026520 gas · 0.000727 ETH ($1.78) |

Each cell is gas used · native cost (ETH on all four chains) · USD at the measured ETH price.
"reuse" re-runs the same script where the topology already exists: zero transactions remain.
"shared modules" is a second deployer deploying ONLY their core: the authority,
bridge, and adapter are shared with the existing deployment (ADAPTER_ADDRESS + BRIDGE_ADDRESS).
"handoff" is the one-time FINALIZE+RENOUNCE cost that makes the deployment permissionless.
After the handoff, permissionless reuse costs 0 deployment gas — the saving equals the
entire fresh-deploy cost for every subsequent user of the same deployment.

On Optimism/Arbitrum/Base the sequencer additionally charges an L1 data fee per
transaction (small, market-dependent) that is not included above.
