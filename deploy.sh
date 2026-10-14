#!/bin/bash
# Deploy Token + Axelar ERC-7786 gateway adapter on every chain.
#
# If the deployer has less than GAS_MIN_WEI native gas on a chain, this script
# opens a pre-filled Relay cross-chain swap in the browser (exact-output, just
# enough for gas) and waits for the funds to arrive before deploying.
#
# Usage: ./deploy.sh <deployer address>
# Env knobs: GAS_MIN_WEI, GAS_BUFFER_WEI, GAS_WAIT_SECS, NO_BROWSER=1
set -euo pipefail

DEPLOYER="${1:?usage: deploy.sh <deployer address>}"
export DEPLOYER

GAS_MIN_WEI="${GAS_MIN_WEI:-2000000000000000}"     # 0.002 ETH
GAS_BUFFER_WEI="${GAS_BUFFER_WEI:-1000000000000000}" # bridge min + 0.001 ETH headroom
GAS_WAIT_SECS="${GAS_WAIT_SECS:-1200}"
POLL_SECS=15
NO_BROWSER="${NO_BROWSER:-0}"

# name|chainId|relay-slug|WETH|USDC
CHAIN_CONFIGS=(
  "mainnet|1|ethereum|0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2|0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"
  "optimism|10|optimism|0x4200000000000000000000000000000000000006|0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85"
  "arbitrum|42161|arbitrum|0x82aF49447D8a07e3bd95BD0d56f35241523fBab1|0xaf88d065e77c8cC2239327C5EDb3A432268e5831"
  "base|8453|base|0x4200000000000000000000000000000000000006|0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913"
)

field() { echo "$1" | cut -d'|' -f"$2"; }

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

  top_up=$(cast from-wei "$need" | sed 's/0*$//; s/\.$/.0/')
  url="https://relay.link/bridge/${slug}?fromChainId=${src_id}&toAddress=${DEPLOYER}&amount=${top_up}&tradeType=EXACT_OUTPUT"
  echo "[$name] low gas ($(cast from-wei "$bal") ETH). Opened a ~${top_up} ETH swap in your browser:"
  echo "    $url"
  open_url "$url"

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
  local name=$1 chain_id=$2 slug=$3 weth=$4 usdc=$5
  ensure_gas "$name" "$chain_id" "$slug"
  echo "[$name] deploying…"
  WETH_ADDR="$weth" USDC_ADDR="$usdc" forge script script/Deploy.s.sol \
    --broadcast \
    --verify \
    --rpc-url "$name" --browser
}

for cfg in "${CHAIN_CONFIGS[@]}"; do
  deploy "$(field "$cfg" 1)" "$(field "$cfg" 2)" "$(field "$cfg" 3)" "$(field "$cfg" 4)" "$(field "$cfg" 5)"
done

echo "All chains deployed."
