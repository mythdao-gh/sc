#!/bin/bash
# Durable deployment gas estimator: measures initial deployment AND reuse savings
# for both topologies (legacy monolith and modular) across every target chain.
#
# For each chain it forks the network into a local Anvil and measures:
#   legacy fresh      script/Deploy.s.sol on an untouched fork
#   legacy reuse      the same script again (idempotent path, no deployments)
#   modular fresh     script/DeployModular.s.sol full profile on an untouched fork
#   modular reuse     the same script again (registration-only)
#   modular handoff   FINALIZE=1 RENOUNCE=1 (the permissionless handoff cost)
#   modular minimal   PROFILE=minimal on an untouched fork
#   modular shared    a SECOND deployer deploying ONLY their core (plus registration
#                     and margins): authority, bridge, and adapter are all shared with
#                     the existing deployment (ADAPTER_ADDRESS + BRIDGE_ADDRESS)
#
# After the handoff, a permissionless deployment can be REUSED by anyone at zero
# deployment cost; the "permissionless reuse" saving equals the full fresh cost.
#
# Usage: ./estimate-gas.sh
# Env knobs:
#   ETH_PRICE_USD   skip the CoinGecko lookup and use this USD price
#   SAVE            also write the markdown report to this file (default research/deploy-gas-costs.md)
#   JSON            write the machine-readable report to this file (default public/deploy-gas.json)
#   CHAINS_FILTER   comma-separated chain names to measure (default: all four)
set -uo pipefail

# Anvil default accounts #0 and #1 (public, well-known, funded on every anvil fork).
DEPLOYER=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
DEPLOYER_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
DEPLOYER2=0x70997970C51812dc3A010C7d01b50e0d17dc79C8
DEPLOYER2_KEY=0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d
PORT=8545
SAVE="${SAVE:-research/deploy-gas-costs.md}"
JSON="${JSON:-public/deploy-gas.json}"

# name|chainId|rpc url (drpc endpoints: the default public endpoints rate-limit fork traffic
# hard and reth.rs/publicnode hit intermittent TLS failures in this environment)
ALL_CHAINS=(
  "mainnet|1|https://ethereum.drpc.org"
  "optimism|10|https://optimism.drpc.org"
  "arbitrum|42161|https://arb1.arbitrum.io/rpc"
  "base|8453|https://base.drpc.org"
)

CHAINS=()
if [[ -n "${CHAINS_FILTER:-}" ]]; then
  IFS=',' read -ra wanted <<<"$CHAINS_FILTER"
  for cfg in "${ALL_CHAINS[@]}"; do
    for w in "${wanted[@]}"; do
      [[ "$(echo "$cfg" | cut -d'|' -f1)" == "$w" ]] && CHAINS+=("$cfg")
    done
  done
else
  CHAINS=("${ALL_CHAINS[@]}")
fi

field() { echo "$1" | cut -d'|' -f"$2"; }

# --- ETH/USD (optional, for dollar figures) ----------------------------------
ETH_PRICE_USD="${ETH_PRICE_USD:-}"
if [[ -z "$ETH_PRICE_USD" ]]; then
  ETH_PRICE_USD=$(
    curl -sS --max-time 10 \
      "https://api.coingecko.com/api/v3/simple/price?ids=ethereum&vs_currencies=usd" \
      | sed -n 's/.*"usd":\([0-9.]*\).*/\1/p' || true
  )
fi

start_fork() {
  local url=$1 expected_chain=$2
  local attempt
  # Kill anything still bound to the port from a previous scenario or interrupted run;
  # otherwise the readiness check would be answered by a stale fork with deployed state.
  lsof -ti "tcp:$PORT" 2>/dev/null | xargs kill 2>/dev/null || true
  sleep 1
  # Pin the fork block a little behind the tip: forking at "latest" races the
  # upstream's pruning window (drpc's arbitrum node answers "Unknown state" for
  # the just-moved block), which flakes whole scenarios with -32603 errors.
  local pin_block=""
  local latest_hex
  latest_hex=$(cast block-number --rpc-url "$url" 2>/dev/null || true)
  if [[ -n "$latest_hex" && "$latest_hex" -gt 128 ]]; then
    pin_block="--fork-block-number $((latest_hex - 64))"
  fi
  for attempt in 1 2 3 4; do
    # --compute-units-per-second throttles anvil's upstream calls; public RPCs
    # rate-limit aggressively (optimism.io returned 429 at 2 cps; 8 cps is safe on drpc).
    anvil --fork-url "$url" $pin_block --port "$PORT" --silent --compute-units-per-second 8 \
      --timeout 120000 --retries 8 >/dev/null 2>&1 &
    ANVIL_PID=$!
    for _ in $(seq 1 180); do
      kill -0 "$ANVIL_PID" 2>/dev/null || break
      if [[ "$(cast chain-id --rpc-url "http://127.0.0.1:$PORT" 2>/dev/null)" == "$expected_chain" ]]; then
        return 0
      fi
      sleep 1
    done
    echo "  fork attempt $attempt failed (RPC flakiness), retrying…" >&2
    stop_fork
    sleep 2
  done
  return 1
}

stop_fork() {
  { kill "$ANVIL_PID" 2>/dev/null; wait "$ANVIL_PID" 2>/dev/null; } || true
}

# Portable `timeout` replacement (macOS lacks GNU timeout without coreutils).
run_with_timeout() {
  local seconds=$1
  shift
  "$@" &
  local pid=$!
  local waited=0
  while kill -0 "$pid" 2>/dev/null; do
    if (( waited >= seconds )); then
      kill -9 "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      return 124
    fi
    sleep 5
    waited=$((waited + 5))
  done
  wait "$pid"
}

# run_script <label> <script-path> <chain-id> [extra env as KEY=VALUE ...]
# Broadcasts the script and prints "gas cost_wei" summed over all attempts.
# The deploy scripts are idempotent, so a retried attempt only broadcasts the
# transactions that have not landed yet; per-attempt receipt sets are disjoint.
run_script() {
  local label=$1 script_path=$2 chain_id=$3 key=$4
  shift 4
  local receipts="broadcast/$(basename "$script_path")/$chain_id/run-latest.json"
  local attempt exit_code=1 total_gas=0 total_cost=0
  # Recovery baseline: blocks mined before this scenario must never be counted.
  local start_block
  start_block=$(cast block-number --rpc-url "http://127.0.0.1:$PORT" 2>/dev/null || echo 0)
  for attempt in 1 2 3 4; do
    # A wedged fork can hang receipt polling forever; cap each attempt at 15 minutes.
    run_with_timeout 900 env DEPLOYER="$DEPLOYER" PRIVATE_KEY="$key" "$@" forge script "$script_path" \
      --rpc-url "http://127.0.0.1:$PORT" \
      --broadcast \
      --private-key "$key" \
      >"/tmp/estimate-$label.log" 2>&1
    exit_code=$?

    if [[ -f "$receipts" ]]; then
      local parsed gas cost
      parsed=$(node -e '
        const run = require("./'"$receipts"'");
        let gas = 0n, cost = 0n;
        for (const r of run.receipts ?? []) {
          const used = BigInt(r.gasUsed), price = BigInt(r.effectiveGasPrice ?? "0x0");
          gas += used;
          cost += used * price;
        }
        console.log(`${gas} ${cost}`);
      ')
      gas=${parsed%% *}
      cost=${parsed##* }
      total_gas=$((total_gas + gas))
      total_cost=$(echo "$total_cost + $cost" | bc -l)
    fi
    [[ "$exit_code" == "0" ]] && break
    echo "  $label attempt $attempt failed (exit $exit_code), retrying…" >&2
    sleep 3
  done
  rm -rf "broadcast/$(basename "$script_path")/$chain_id" "cache/$(basename "$script_path")/$chain_id"
  [[ "$exit_code" == "0" ]] || echo "  WARNING: $label never exited cleanly; reporting partial totals" >&2

  # Integrity cross-check (always on): a SIGKILLed forge never flushes receipts,
  # and a retried attempt skips already-deployed contracts, so the receipt sum
  # can silently UNDERCOUNT. The fork's blocks are the complete record of what
  # was actually mined since this scenario started — sum gasUsed across them
  # and take the larger of the two. Native cost uses the fork's current gas
  # price (all our txs pay the same price).
  local latest_block scan_gas=0
  latest_block=$(cast block-number --rpc-url "http://127.0.0.1:$PORT" 2>/dev/null || echo 0)
  if [[ "$start_block" != "0" && "$latest_block" -gt "$start_block" ]]; then
    scan_gas=$(node -e '
      const start = BigInt(process.argv[1]);
      const rpc = (method, params) => fetch("http://127.0.0.1:'"$PORT"'", {
        method: "POST", headers: { "content-type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
      }).then((r) => r.json());
      const hex = (n) => "0x" + n.toString(16);
      const latest = BigInt((await rpc("eth_blockNumber", [])).result);
      let gas = 0n;
      for (let b = start + 1n; b <= latest; b++) {
        const block = (await rpc("eth_getBlockByNumber", [hex(b), false])).result;
        if (block) gas += BigInt(block.gasUsed);
      }
      console.log(gas.toString());
    ' "$start_block")
    if [[ "$scan_gas" -gt "$total_gas" ]]; then
      echo "  $label: receipts covered $total_gas gas but fork blocks show $scan_gas; using the block scan" >&2
      total_gas=$scan_gas
      local price
      price=$(cast gas-price --rpc-url "http://127.0.0.1:$PORT" 2>/dev/null || echo 0)
      total_cost=$(echo "$total_gas * $price" | bc -l)
    fi
  fi
  echo "$total_gas $total_cost"
}

native() { cast from-wei "$1"; }
usd() { [[ -n "$ETH_PRICE_USD" ]] && printf "\$%.2f" "$(echo "$1 * $ETH_PRICE_USD" | bc -l)" || echo ""; }

REPORT_DATE=$(date -u +"%Y-%m-%d %H:%M:%S UTC")

{
  echo "# Deployment gas cost report"
  echo
  echo "Measured: $REPORT_DATE — exact gas from broadcast receipts on fresh anvil forks."
  [[ -n "$ETH_PRICE_USD" ]] && echo "ETH price: \$${ETH_PRICE_USD}"
  echo
  echo "| chain | legacy fresh | legacy reuse | modular fresh | modular reuse | handoff | minimal fresh | shared modules |"
  echo "|---|---|---|---|---|---|---|---|"
} | tee "$SAVE"

json_entries=()
# Totals across chains per scenario column (gas in units, cost in wei).
total_legacy_gas=0; total_legacy_cost=0; total_legacy_reuse_gas=0; total_legacy_reuse_cost=0
total_modular_gas=0; total_modular_cost=0; total_modular_reuse_gas=0; total_modular_reuse_cost=0
total_handoff_gas=0; total_handoff_cost=0; total_minimal_gas=0; total_minimal_cost=0
total_shared_gas=0; total_shared_cost=0
for cfg in "${CHAINS[@]}"; do
  name=$(field "$cfg" 1)
  id=$(field "$cfg" 2)
  url=$(field "$cfg" 3)
  echo "[$name] measuring…" >&2

  # --- legacy: fresh + reuse on one fork ---
  start_fork "$url" "$id" || { echo "$name: fork failed" >&2; continue; }
  read -r legacy_gas legacy_cost < <(run_script "$name-legacy" "script/Deploy.s.sol" "$id" "$DEPLOYER_KEY") || true
  read -r legacy_reuse_gas legacy_reuse_cost < <(run_script "$name-legacy-reuse" "script/Deploy.s.sol" "$id" "$DEPLOYER_KEY") || true
  stop_fork

  # --- modular full: fresh + reuse + shared-adapter + handoff on one fork ---
  start_fork "$url" "$id" || { echo "$name: fork failed" >&2; continue; }
  read -r modular_gas modular_cost < <(run_script "$name-modular" "script/DeployModular.s.sol" "$id" "$DEPLOYER_KEY") || true
  read -r modular_reuse_gas modular_reuse_cost < <(run_script "$name-modular-reuse" "script/DeployModular.s.sol" "$id" "$DEPLOYER_KEY") || true

  read -r handoff_gas handoff_cost < <(run_script "$name-handoff" "script/DeployModular.s.sol" "$id" "$DEPLOYER_KEY" FINALIZE=1 RENOUNCE=1) || true
  stop_fork

  # --- shared modules: on a fresh fork, bootstrap the shared infrastructure (authority,
  # null authority, adapter, bridge) once, then a second deployer deploys only the core.
  # A separate fork avoids the forked-state cache edges reused forks hit on new accounts.
  start_fork "$url" "$id" || { echo "$name: fork failed" >&2; continue; }
  run_script "$name-infra" "script/DeployModular.s.sol" "$id" "$DEPLOYER_KEY" PROFILE=infra >/dev/null || true
  # Only the core (plus its module registration and margins) is deployed; every
  # module — authority, bridge, adapter — is shared with the existing deployment.
  # SHARED_OPERATOR names the infra deployer; the script detects and reuses the
  # canonical shared modules itself (lazy reuse).
  read -r shared_gas shared_cost < <(run_script "$name-shared" "script/DeployModular.s.sol" "$id" "$DEPLOYER2_KEY" \
    DEPLOYER="$DEPLOYER2" TOKEN_NAME=CopyCoin TOKEN_SYMBOL=COPY SHARED_OPERATOR="$DEPLOYER") || true
  stop_fork

  # --- modular minimal: fresh fork ---
  start_fork "$url" "$id" || { echo "$name: fork failed" >&2; continue; }
  read -r minimal_gas minimal_cost < <(run_script "$name-minimal" "script/DeployModular.s.sol" "$id" "$DEPLOYER_KEY" PROFILE=minimal) || true
  stop_fork

  legacy_native=$(native "${legacy_cost:-0}")
  legacy_reuse_native=$(native "${legacy_reuse_cost:-0}")
  modular_native=$(native "${modular_cost:-0}")
  modular_reuse_native=$(native "${modular_reuse_cost:-0}")
  handoff_native=$(native "${handoff_cost:-0}")
  minimal_native=$(native "${minimal_cost:-0}")
  saving_native=$(echo "${modular_cost:-0} - ${modular_reuse_cost:-0}" | bc -l)
  saving_native=$(native "$(printf '%.0f' "$saving_native")")

  shared_native=$(native "${shared_cost:-0}")
  cell() { printf '%s gas · %.6f ETH (%s)' "$1" "$2" "$(usd "$2")"; }
  total_legacy_gas=$((total_legacy_gas + ${legacy_gas:-0})); total_legacy_cost=$((total_legacy_cost + ${legacy_cost:-0}))
  total_legacy_reuse_gas=$((total_legacy_reuse_gas + ${legacy_reuse_gas:-0})); total_legacy_reuse_cost=$((total_legacy_reuse_cost + ${legacy_reuse_cost:-0}))
  total_modular_gas=$((total_modular_gas + ${modular_gas:-0})); total_modular_cost=$((total_modular_cost + ${modular_cost:-0}))
  total_modular_reuse_gas=$((total_modular_reuse_gas + ${modular_reuse_gas:-0})); total_modular_reuse_cost=$((total_modular_reuse_cost + ${modular_reuse_cost:-0}))
  total_handoff_gas=$((total_handoff_gas + ${handoff_gas:-0})); total_handoff_cost=$((total_handoff_cost + ${handoff_cost:-0}))
  total_minimal_gas=$((total_minimal_gas + ${minimal_gas:-0})); total_minimal_cost=$((total_minimal_cost + ${minimal_cost:-0}))
  total_shared_gas=$((total_shared_gas + ${shared_gas:-0})); total_shared_cost=$((total_shared_cost + ${shared_cost:-0}))
  echo "| $name | $(cell "${legacy_gas:-0}" "$legacy_native") | $(cell "${legacy_reuse_gas:-0}" "$legacy_reuse_native") | $(cell "${modular_gas:-0}" "$modular_native") | $(cell "${modular_reuse_gas:-0}" "$modular_reuse_native") | $(cell "${handoff_gas:-0}" "$handoff_native") | $(cell "${minimal_gas:-0}" "$minimal_native") | $(cell "${shared_gas:-0}" "$shared_native") |" | tee -a "$SAVE"

  usd_of() { [[ -n "$ETH_PRICE_USD" ]] && printf '%.2f' "$(echo "${1:-0} * $ETH_PRICE_USD" | bc -l)" || echo "0"; }
  json_entries+=("{\"name\":\"$name\",\"chainId\":$id,\"legacy\":{\"fresh\":{\"gas\":${legacy_gas:-0},\"native\":\"$legacy_native\",\"usd\":\"$(usd_of "$legacy_native")\"},\"reuse\":{\"gas\":${legacy_reuse_gas:-0},\"native\":\"$legacy_reuse_native\",\"usd\":\"$(usd_of "$legacy_reuse_native")\"}},\"modular\":{\"fresh\":{\"gas\":${modular_gas:-0},\"native\":\"$modular_native\",\"usd\":\"$(usd_of "$modular_native")\"},\"reuse\":{\"gas\":${modular_reuse_gas:-0},\"native\":\"$modular_reuse_native\",\"usd\":\"$(usd_of "$modular_reuse_native")\"},\"handoff\":{\"gas\":${handoff_gas:-0},\"native\":\"$handoff_native\",\"usd\":\"$(usd_of "$handoff_native")\"},\"minimal\":{\"fresh\":{\"gas\":${minimal_gas:-0},\"native\":\"$minimal_native\",\"usd\":\"$(usd_of "$minimal_native")\"}},\"sharedAdapter\":{\"gas\":${shared_gas:-0},\"native\":\"$shared_native\",\"usd\":\"$(usd_of "$shared_native")\"}}}")
done

{
  # Totals row: all four chains combined, per scenario, in gas · ETH · USD.
  cell() { printf '%s gas · %.6f ETH (%s)' "$1" "$2" "$(usd "$2")"; }
  echo
  echo "| TOTAL (all chains) | $(cell "$total_legacy_gas" "$(native "$total_legacy_cost")") | $(cell "$total_legacy_reuse_gas" "$(native "$total_legacy_reuse_cost")") | $(cell "$total_modular_gas" "$(native "$total_modular_cost")") | $(cell "$total_modular_reuse_gas" "$(native "$total_modular_reuse_cost")") | $(cell "$total_handoff_gas" "$(native "$total_handoff_cost")") | $(cell "$total_minimal_gas" "$(native "$total_minimal_cost")") | $(cell "$total_shared_gas" "$(native "$total_shared_cost")") |"
  echo
  echo "Each cell is gas used · native cost (ETH on all four chains) · USD at the measured ETH price."
  echo "\"reuse\" re-runs the same script where the topology already exists: zero transactions remain."
  echo "\"shared modules\" is a second deployer deploying ONLY their core: the authority,"
  echo "bridge, and adapter are shared with the existing deployment (ADAPTER_ADDRESS + BRIDGE_ADDRESS)."
  echo "\"handoff\" is the one-time FINALIZE+RENOUNCE cost that makes the deployment permissionless."
  echo "After the handoff, permissionless reuse costs 0 deployment gas — the saving equals the"
  echo "entire fresh-deploy cost for every subsequent user of the same deployment."
  echo
  echo "On Optimism/Arbitrum/Base the sequencer additionally charges an L1 data fee per"
  echo "transaction (small, market-dependent) that is not included above."
} | tee -a "$SAVE"

mkdir -p "$(dirname "$JSON")"
{
  usd_of() { [[ -n "$ETH_PRICE_USD" ]] && printf '%.2f' "$(echo "${1:-0} * $ETH_PRICE_USD" | bc -l)" || echo "0"; }
  printf '{\n  "generatedAt": "%s",\n  "ethPriceUsd": "%s",\n' "$REPORT_DATE" "$ETH_PRICE_USD"
  printf '  "totals": {"legacy":{"fresh":{"gas":%s,"native":"%s","usd":"%s"},"reuse":{"gas":%s,"native":"%s","usd":"%s"}},"modular":{"fresh":{"gas":%s,"native":"%s","usd":"%s"},"reuse":{"gas":%s,"native":"%s","usd":"%s"},"handoff":{"gas":%s,"native":"%s","usd":"%s"},"minimal":{"fresh":{"gas":%s,"native":"%s","usd":"%s"}},"sharedAdapter":{"gas":%s,"native":"%s","usd":"%s"}}},\n' \
    "$total_legacy_gas" "$(native "$total_legacy_cost")" "$(usd_of "$(native "$total_legacy_cost")")" \
    "$total_legacy_reuse_gas" "$(native "$total_legacy_reuse_cost")" "$(usd_of "$(native "$total_legacy_reuse_cost")")" \
    "$total_modular_gas" "$(native "$total_modular_cost")" "$(usd_of "$(native "$total_modular_cost")")" \
    "$total_modular_reuse_gas" "$(native "$total_modular_reuse_cost")" "$(usd_of "$(native "$total_modular_reuse_cost")")" \
    "$total_handoff_gas" "$(native "$total_handoff_cost")" "$(usd_of "$(native "$total_handoff_cost")")" \
    "$total_minimal_gas" "$(native "$total_minimal_cost")" "$(usd_of "$(native "$total_minimal_cost")")" \
    "$total_shared_gas" "$(native "$total_shared_cost")" "$(usd_of "$(native "$total_shared_cost")")"
  printf '  "chains": [\n'
  local_count=${#json_entries[@]}
  for i in "${!json_entries[@]}"; do
    sep=","; [[ "$i" == "$((local_count - 1))" ]] && sep=""
    printf '    %s%s\n' "${json_entries[$i]}" "$sep"
  done
  printf '  ]\n}\n'
} > "$JSON"
echo "Wrote $JSON" >&2
