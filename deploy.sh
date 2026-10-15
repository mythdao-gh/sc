#!/bin/bash
# Deploy Token + Axelar ERC-7786 gateway adapter on every chain.
#
# If the deployer has less than GAS_MIN_WEI native gas on a chain, this script
# either opens a pre-filled Relay cross-chain swap in the browser, or (when
# AUTO_TOP_UP=1 and DEPLOYER_PRIVATE_KEY is explicitly supplied) quotes and
# signs the exact-output native swap automatically before deploying.
#
# Usage: ./deploy.sh <deployer address>
# Env knobs: GAS_MIN_WEI, GAS_BUFFER_WEI, GAS_WAIT_SECS, NO_BROWSER=1,
#             AUTO_TOP_UP=1, DEPLOYER_PRIVATE_KEY, RELAY_API_KEY, RELAY_API_URL
set -euo pipefail

DEPLOYER="${1:?usage: deploy.sh <deployer address>}"
export DEPLOYER

GAS_MIN_WEI="${GAS_MIN_WEI:-2000000000000000}"     # 0.002 ETH
GAS_BUFFER_WEI="${GAS_BUFFER_WEI:-1000000000000000}" # bridge min + 0.001 ETH headroom
GAS_WAIT_SECS="${GAS_WAIT_SECS:-1200}"
POLL_SECS=15
NO_BROWSER="${NO_BROWSER:-0}"
AUTO_TOP_UP="${AUTO_TOP_UP:-0}"
DEPLOYER_PRIVATE_KEY="${DEPLOYER_PRIVATE_KEY:-}"
RELAY_API_URL="${RELAY_API_URL:-https://api.relay.link}"
RELAY_API_KEY="${RELAY_API_KEY:-}"

# name|chainId|relay-slug (WETH/USDC margin addresses live in script/Deploy.s.sol)
CHAIN_CONFIGS=(
  "mainnet|1|ethereum"
  "optimism|10|optimism"
  "arbitrum|42161|arbitrum"
  "base|8453|base"
)

field() { echo "$1" | cut -d'|' -f"$2"; }

rpc_name_for_id() {
  local wanted=$1 cfg
  for cfg in "${CHAIN_CONFIGS[@]}"; do
    if [[ "$(field "$cfg" 2)" == "$wanted" ]]; then
      field "$cfg" 1
      return 0
    fi
  done
  return 1
}

if [[ "$AUTO_TOP_UP" == "1" ]]; then
  command -v jq >/dev/null || { echo "AUTO_TOP_UP=1 requires jq" >&2; exit 1; }
  [[ -n "$DEPLOYER_PRIVATE_KEY" ]] || { echo "AUTO_TOP_UP=1 requires DEPLOYER_PRIVATE_KEY" >&2; exit 1; }
  [[ -n "$RELAY_API_KEY" ]] || { echo "AUTO_TOP_UP=1 requires RELAY_API_KEY" >&2; exit 1; }
  key_address=$(cast wallet address --private-key "$DEPLOYER_PRIVATE_KEY")
  normalized_key_address=$(printf '%s' "$key_address" | tr '[:upper:]' '[:lower:]')
  normalized_deployer=$(printf '%s' "$DEPLOYER" | tr '[:upper:]' '[:lower:]')
  [[ "$normalized_key_address" == "$normalized_deployer" ]] || {
    echo "DEPLOYER_PRIVATE_KEY does not belong to $DEPLOYER" >&2
    exit 1
  }
fi

balance_wei() {
  cast balance "$DEPLOYER" --rpc-url "$1" 2>/dev/null || echo 0
}

open_url() {
  local url=$1
  if [[ "$NO_BROWSER" == "1" ]]; then
    echo "    open manually: $url"
    return
  fi
  case "$(uname -s)" in
    Darwin) open "$url" ;;
    Linux) (xdg-open "$url" >/dev/null 2>&1 &) ;;
    *) echo "    open manually: $url" ;;
  esac
}

# Pick a donor chain with enough balance to fund the top-up.
pick_source_chain() {
  local need=$1 target=$2 cfg name chain_id bal
  for cfg in "${CHAIN_CONFIGS[@]}"; do
    name=$(field "$cfg" 1)
    chain_id=$(field "$cfg" 2)
    [[ "$name" == "$target" ]] && continue
    bal=$(balance_wei "$name")
    if (( $(echo "$bal >= $need + $GAS_MIN_WEI" | bc -l) )); then
      echo "$chain_id"
      return 0
    fi
  done
  [[ "$target" != "mainnet" ]] && echo 1 || echo ""
}

auto_relay_top_up() {
  local target_name=$1 target_id=$2 need=$3 src_id=$4
  local source_name body quote source_amount source_gas source_balance tx_count tx from to data value item_chain
  source_name=$(rpc_name_for_id "$src_id") || { echo "[$target_name] unknown Relay source chain $src_id" >&2; return 1; }
  body=$(jq -n \
    --arg user "$DEPLOYER" \
    --argjson originChainId "$src_id" \
    --argjson destinationChainId "$target_id" \
    --arg amount "$need" \
    '{user:$user, recipient:$user, originChainId:$originChainId, destinationChainId:$destinationChainId,
      originCurrency:"0x0000000000000000000000000000000000000000",
      destinationCurrency:"0x0000000000000000000000000000000000000000",
      tradeType:"EXACT_OUTPUT", amount:$amount}')

  local -a curl_args=(-sS -X POST -H "content-type: application/json")
  [[ -n "$RELAY_API_KEY" ]] && curl_args+=( -H "x-api-key: $RELAY_API_KEY" )
  if ! quote=$(curl "${curl_args[@]}" --data "$body" "$RELAY_API_URL/quote/v2"); then
    echo "[$target_name] Relay quote request failed" >&2
    return 1
  fi
  if [[ "$(jq -r '.steps // [] | length' <<<"$quote")" == "0" ]]; then
    echo "[$target_name] Relay quote failed: $(jq -r '.message // .error // "no executable steps"' <<<"$quote")" >&2
    return 1
  fi
  if [[ "$(jq -r '[.steps[] | select((.kind // "transaction") != "transaction") | (.items // [])[]] | length' <<<"$quote")" != "0" ]]; then
    echo "[$target_name] Relay returned a signature step; automatic top-up only accepts native transactions" >&2
    return 1
  fi

  source_amount=$(jq -r '.details.currencyIn.amount // empty' <<<"$quote")
  source_gas=$(jq -r '.fees.gas.amount // "0"' <<<"$quote")
  [[ "$source_amount" =~ ^[0-9]+$ && "$source_gas" =~ ^[0-9]+$ ]] || {
    echo "[$target_name] Relay quote did not include valid source amounts" >&2
    return 1
  }
  source_balance=$(balance_wei "$source_name")
  if (( $(echo "$source_balance < $source_amount + $source_gas + $GAS_BUFFER_WEI" | bc -l) )); then
    echo "[$target_name] source chain $source_name cannot pay the Relay input and its gas" >&2
    return 1
  fi

  tx_count=$(jq '[.steps[] | select((.kind // "transaction") == "transaction") | (.items // [])[] | .data] | length' <<<"$quote")
  local tx_index
  for ((tx_index=0; tx_index<tx_count; tx_index++)); do
    tx=$(jq -c "[.steps[] | select((.kind // \"transaction\") == \"transaction\") | (.items // [])[] | .data][$tx_index]" <<<"$quote")
    from=$(jq -r '.from // empty' <<<"$tx")
    to=$(jq -r '.to // empty' <<<"$tx")
    data=$(jq -r '.data // "0x"' <<<"$tx")
    value=$(jq -r '.value // "0"' <<<"$tx")
    item_chain=$(jq -r '.chainId // empty' <<<"$tx")
    [[ -z "$from" || "$(printf '%s' "$from" | tr '[:upper:]' '[:lower:]')" == "$normalized_deployer" ]] || {
      echo "[$target_name] Relay returned a transaction for a different wallet" >&2
      return 1
    }
    [[ "$item_chain" == "$src_id" && "$to" =~ ^0x[0-9a-fA-F]{40}$ && "$data" =~ ^0x[0-9a-fA-F]*$ ]] || {
      echo "[$target_name] Relay returned an unexpected transaction target or chain" >&2
      return 1
    }
    echo "[$target_name] signing Relay gas swap on $source_name…"
    cast send "$to" --data "$data" --value "$value" \
      --rpc-url "$source_name" --private-key "$DEPLOYER_PRIVATE_KEY" >/dev/null
  done
}

ensure_gas() {
  local name=$1 chain_id=$2 slug=$3
  local bal need top_up src_id url waited=0
  bal=$(balance_wei "$name")
  if (( $(echo "$bal >= $GAS_MIN_WEI" | bc -l) )); then
    echo "[$name] gas ok: $(cast from-wei "$bal") ETH"
    return 0
  fi

  need=$(echo "$GAS_MIN_WEI + $GAS_BUFFER_WEI - $bal" | bc -l)
  src_id=$(pick_source_chain "$need" "$name")
  [[ -z "$src_id" ]] && { echo "[$name] no chain has funds to top up from" >&2; return 1; }

  if [[ "$AUTO_TOP_UP" == "1" ]]; then
    echo "[$name] low gas ($(cast from-wei "$bal") ETH). Requesting an automatic Relay swap…"
    auto_relay_top_up "$name" "$chain_id" "$need" "$src_id"
  else
    top_up=$(cast from-wei "$need" | sed 's/0*$//; s/\.$/.0/')
    url="https://relay.link/bridge/${slug}?fromChainId=${src_id}&toAddress=${DEPLOYER}&amount=${top_up}&tradeType=EXACT_OUTPUT"
    echo "[$name] low gas ($(cast from-wei "$bal") ETH). Opened a ~${top_up} ETH swap in your browser:"
    echo "    $url"
    open_url "$url"
  fi

  while (( waited < GAS_WAIT_SECS )); do
    sleep "$POLL_SECS"
    waited=$((waited + POLL_SECS))
    bal=$(balance_wei "$name")
    if (( $(echo "$bal >= $GAS_MIN_WEI" | bc -l) )); then
      echo "[$name] gas arrived: $(cast from-wei "$bal") ETH"
      return 0
    fi
    echo "[$name] waiting for gas… (${waited}s, balance $(cast from-wei "$bal") ETH)"
  done
  echo "[$name] timed out waiting for gas top-up" >&2
  return 1
}

deploy() {
  local name=$1 chain_id=$2 slug=$3
  ensure_gas "$name" "$chain_id" "$slug"
  echo "[$name] deploying…"
  if [[ "$AUTO_TOP_UP" == "1" ]]; then
    forge script script/Deploy.s.sol \
      --broadcast \
      --verify \
      --rpc-url "$name" --private-key "$DEPLOYER_PRIVATE_KEY"
  else
    forge script script/Deploy.s.sol \
      --broadcast \
      --verify \
      --rpc-url "$name" --browser
  fi
}

for cfg in "${CHAIN_CONFIGS[@]}"; do
  deploy "$(field "$cfg" 1)" "$(field "$cfg" 2)" "$(field "$cfg" 3)"
done

echo "All chains deployed."
