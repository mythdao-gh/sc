#!/bin/bash
# Estimate the upfront cost of running script/Deploy.s.sol on every chain.
#
# Forks each network into a local Anvil, broadcasts the full deploy script
# against the fork, and reads real transaction receipts from the broadcast
# artifacts — exact gas used per chain, priced at the network's live gas price.
#
# Usage: ./estimate-gas.sh
# Env knobs:
#   ETH_PRICE_USD   skip the CoinGecko lookup and use this USD price
#   SAVE            also append the report to this file (e.g. gas-estimates.md)
set -uo pipefail

# Anvil default account #0 (public, well-known, funded on every anvil fork).
DEPLOYER=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
DEPLOYER_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
PORT=8545

# name|chainId|rpc url (mirrors foundry.toml)
CHAINS=(
  "mainnet|1|https://ethereum.reth.rs/rpc"
  "optimism|10|https://mainnet.optimism.io"
  "arbitrum|42161|https://arb1.arbitrum.io/rpc"
  "base|8453|https://mainnet.base.org"
)

field() { echo "$1" | cut -d'|' -f"$2"; }

# --- ETH/USD (optional, for a dollar figure) -------------------------------
ETH_PRICE_USD="${ETH_PRICE_USD:-}"
if [[ -z "$ETH_PRICE_USD" ]]; then
  ETH_PRICE_USD=$(
    curl -sS --max-time 10 \
      "https://api.coingecko.com/api/v3/simple/price?ids=ethereum&vs_currencies=usd" \
      | sed -n 's/.*"usd":\([0-9.]*\).*/\1/p' || true
  )
fi

pad() { printf "%-${2}s" "$1"; }
LINE="-----------------------------------------------------------------------------------------------------"

{
  echo "# Deployment gas estimate ($(date -u +"%Y-%m-%d %H:%M:%S UTC"))"
  echo
  [[ -n "$ETH_PRICE_USD" ]] && echo "ETH price: \$${ETH_PRICE_USD}"
  echo
  pad "chain" 12; pad "gas used" 12; pad "gas price" 15; pad "cost (native)" 20; echo "cost (USD)"
  echo "$LINE"
} | tee "${SAVE:-/dev/null}"

total_gas=0
total_cost="0"
for cfg in "${CHAINS[@]}"; do
  name=$(field "$cfg" 1)
  id=$(field "$cfg" 2)
  url=$(field "$cfg" 3)

  ready=0
  for attempt in 1 2 3 4; do
    # --compute-units-per-second throttles anvil's upstream calls; public RPCs
    # rate-limit aggressively (optimism.io returned 429 without this).
    anvil --fork-url "$url" --port "$PORT" --silent --compute-units-per-second 2 >/dev/null 2>&1 &
    anvil_pid=$!
    trap 'kill "$anvil_pid" 2>/dev/null; wait "$anvil_pid" 2>/dev/null' EXIT
    for _ in $(seq 1 180); do
      kill -0 "$anvil_pid" 2>/dev/null || break
      cast chain-id --rpc-url "http://127.0.0.1:$PORT" >/dev/null 2>&1 && { ready=1; break; }
      sleep 1
    done
    [[ "$ready" == "1" ]] && break
    echo "$name: fork attempt $attempt failed (RPC flakiness), retrying…" >&2
    { kill "$anvil_pid" 2>/dev/null; wait "$anvil_pid" 2>/dev/null; } || true
    sleep 2
  done
  if [[ "$ready" != "1" ]]; then
    echo "$name: anvil fork failed to start (check RPC access)" >&2
    continue
  fi

  deployed=0
  for attempt in 1 2 3; do
    DEPLOYER=$DEPLOYER forge script script/Deploy.s.sol \
      --rpc-url "http://127.0.0.1:$PORT" \
      --broadcast \
      --private-key "$DEPLOYER_KEY" \
      >/tmp/estimate-$name.log 2>&1 && { deployed=1; break; }
    echo "$name: deploy attempt $attempt failed, retrying…" >&2
    sleep 3
  done
  if [[ "$deployed" != "1" ]]; then
    echo "$name: deploy simulation failed" >&2
    tail -5 "/tmp/estimate-$name.log" >&2
    { kill "$anvil_pid" 2>/dev/null; wait "$anvil_pid" 2>/dev/null; } || true
    continue
  fi

  receipts="broadcast/Deploy.s.sol/$id/run-latest.json"
  read -r gas cost_wei gwei < <(node -e '
    const run = require("./'"$receipts"'");
    const receipts = run.receipts ?? [];
    let gas = 0n, cost = 0n, maxPrice = 0n;
    for (const r of receipts) {
      const used = BigInt(r.gasUsed), price = BigInt(r.effectiveGasPrice ?? "0x0");
      gas += used;
      cost += used * price;
      if (price > maxPrice) maxPrice = price;
    }
    const gwei = Number(maxPrice) / 1e9;
    console.log(`${gas} ${cost} ${gwei}`);
  ')
  # Remove the fork-broadcast artifacts immediately: they are NOT real deployments.
  rm -rf "broadcast/Deploy.s.sol/$id" "cache/Deploy.s.sol/$id"
  { kill "$anvil_pid" 2>/dev/null; wait "$anvil_pid" 2>/dev/null; } || true
  trap - EXIT

  cost=$(cast from-wei "$cost_wei")
  usd=""
  [[ -n "$ETH_PRICE_USD" ]] && usd=$(printf "\$%.2f" "$(echo "$cost * $ETH_PRICE_USD" | bc -l)")

  {
    pad "$name" 12; pad "$gas" 12; pad "$gwei" 15; pad "$cost" 20; echo "$usd"
  } | tee -a "${SAVE:-/dev/null}"

  total_gas=$((total_gas + gas))
  total_cost=$(echo "$total_cost + $cost" | bc -l)
done

{
  echo "$LINE"
  total_usd=""
  [[ -n "$ETH_PRICE_USD" ]] && total_usd=$(printf "\$%.2f" "$(echo "$total_cost * $ETH_PRICE_USD" | bc -l)")
  pad "TOTAL" 12; pad "$total_gas" 12; pad "" 15; pad "$(printf '%.8f' "$total_cost")" 20; echo "$total_usd"
  echo
  echo "Note: gas used and fees come from exact broadcast receipts on a fresh fork (prices as of"
  echo "fork block). On Optimism/Arbitrum/Base the sequencer additionally charges an L1 data fee"
  echo "per transaction (small, market-dependent) that is not included above."
} | tee -a "${SAVE:-/dev/null}"
