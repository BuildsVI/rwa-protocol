#!/usr/bin/env bash
#
# launch.sh — end-to-end RWAX launch on Robinhood Chain.
#
#   ./script/launch.sh preflight     # read-only. checks everything, signs nothing.
#   ./script/launch.sh deploy        # phase 1: contracts
#   ./script/launch.sh liquidity     # phase 2: create + seed the RWAX/WETH pool
#   ./script/launch.sh configure     # phase 3: basket, TWAP, buffer
#   ./script/launch.sh verify        # phase 4: source verification on Blockscout
#   ./script/launch.sh frontend      # phase 5: write addresses into web/
#   ./script/launch.sh smoke         # phase 6: post-launch read-only sanity pass
#
#   ./script/launch.sh all           # 1 -> 5 in order, pausing between phases
#
# Reads .env.launch. Never echoes the private key. Every broadcasting phase
# prints exactly what it is about to do and waits for confirmation unless
# LAUNCH_YES=1 is set.
#
set -euo pipefail

# Force C numeric formatting. On a machine with a European locale, printf "%.6f"
# emits "1,500000" and every awk comparison downstream fails to parse it — the
# launch then refuses to start, claiming a funded wallet is empty.
export LC_ALL=C
export LC_NUMERIC=C

cd "$(dirname "$0")/.."
ROOT="$PWD"

# ---- pretty ----------------------------------------------------------------
if [ -t 1 ]; then
  B=$'\033[1m'; R=$'\033[31m'; G=$'\033[32m'; Y=$'\033[33m'; C=$'\033[36m'; D=$'\033[2m'; N=$'\033[0m'
else
  B=""; R=""; G=""; Y=""; C=""; D=""; N=""
fi
say()  { printf "%s\n" "$*"; }
head_() { printf "\n%s%s%s\n%s\n" "$B" "$*" "$N" "$(printf '─%.0s' $(seq 1 ${#1}))"; }
ok()   { printf "  %s✓%s %s\n" "$G" "$N" "$*"; }
bad()  { printf "  %s✗%s %s\n" "$R" "$N" "$*"; }
warn() { printf "  %s!%s %s\n" "$Y" "$N" "$*"; }
info() { printf "  %s%s%s\n" "$D" "$*" "$N"; }
die()  { printf "\n%serror:%s %s\n\n" "$R" "$N" "$*" >&2; exit 1; }

confirm() {
  [ "${LAUNCH_YES:-0}" = "1" ] && return 0
  printf "\n%s%s%s\n" "$Y" "$1" "$N"
  read -r -p "  type 'yes' to broadcast: " reply
  [ "$reply" = "yes" ] || die "aborted by operator"
}

# ---- env -------------------------------------------------------------------
ENV_FILE="${ENV_FILE:-.env.launch}"
[ -f "$ENV_FILE" ] || die "$ENV_FILE not found. Copy .env.launch.example and fill it in."
set -a; # shellcheck disable=SC1090
source "$ENV_FILE"; set +a

: "${CHAIN_ID:?CHAIN_ID missing from $ENV_FILE}"
: "${RPC_URL:?RPC_URL missing from $ENV_FILE}"
: "${DEPLOYER_PRIVATE_KEY:?DEPLOYER_PRIVATE_KEY missing from $ENV_FILE}"

DEPLOYMENTS_DIR="$ROOT/deployments"
mkdir -p "$DEPLOYMENTS_DIR"
export DEPLOYMENT_JSON="$DEPLOYMENTS_DIR/$CHAIN_ID.json"

DEPLOYER=$(cast wallet address --private-key "$DEPLOYER_PRIVATE_KEY")
export GOVERNOR_ADDRESS="${GOVERNOR_ADDRESS:-$DEPLOYER}"
export GUARDIAN_ADDRESS="${GUARDIAN_ADDRESS:-$DEPLOYER}"
export OPS_RECEIVER="${OPS_RECEIVER:-$DEPLOYER}"

FORGE_FLAGS=(--rpc-url "$RPC_URL" --private-key "$DEPLOYER_PRIVATE_KEY" --broadcast --slow)
[ "${LAUNCH_LEGACY_TX:-0}" = "1" ] && FORGE_FLAGS+=(--legacy)

# =============================================================================
#  PREFLIGHT
# =============================================================================
phase_preflight() {
  head_ "Preflight — nothing is signed in this phase"

  info "deployer  $DEPLOYER"
  info "governor  $GOVERNOR_ADDRESS"
  info "guardian  $GUARDIAN_ADDRESS"
  info "chain     $CHAIN_ID"

  local onchain
  onchain=$(cast chain-id --rpc-url "$RPC_URL")
  [ "$onchain" = "$CHAIN_ID" ] || die "RPC is chain $onchain, .env.launch says $CHAIN_ID"
  ok "RPC reachable, chain id matches"

  head_ "Toolchain"
  command -v forge >/dev/null || die "forge not found"
  command -v cast  >/dev/null || die "cast not found"
  command -v node  >/dev/null || die "node not found"
  ok "forge $(forge --version | head -1 | awk '{print $3}')"

  forge build >/dev/null 2>&1 || die "forge build failed"
  ok "contracts compile"

  if forge test >/dev/null 2>&1; then
    ok "test suite passes"
  else
    bad "test suite FAILS — fix before launching"
    forge test 2>&1 | tail -20
    die "refusing to continue with a red suite"
  fi

  head_ "External addresses"
  CHAIN_ID="$CHAIN_ID" RPC_URL="$RPC_URL" node script/verify-addresses.js \
    || die "address verification failed — do not deploy"

  head_ "Deployer funding"
  # The launch counterparty is WETH, so the pool side is funded with the chain's
  # native ETH — the deployer needs the liquidity AND the gas, not just gas.
  local bal balEth needPool needGas needTotal
  bal=$(cast balance "$DEPLOYER" --rpc-url "$RPC_URL")
  balEth=$(cast to-unit "$bal" ether)
  needPool=$(node -e "console.log(Number(BigInt(process.env.INITIAL_QUOTE_AMOUNT||'0'))/1e18)")
  needGas="${MIN_ETH:-0.05}"
  needTotal=$(awk "BEGIN{printf \"%.6f\", $needPool + $needGas}")

  info "ETH balance:  $balEth"
  info "needs:        $needPool for the pool + $needGas for gas = $needTotal"
  if awk "BEGIN{exit !($balEth >= $needTotal)}"; then
    ok "ETH sufficient"
  else
    bad "ETH too low: have $balEth, need ~$needTotal"
    die "fund $DEPLOYER with ETH on chain $CHAIN_ID first"
  fi

  # USDG is only needed to seed the Buffer, and that is optional at launch.
  local usdgBal usdgHuman needUsdg
  needUsdg=$(node -e "console.log(Number(BigInt(process.env.BUFFER_SEED_USDG||'0'))/1e6)")
  if awk "BEGIN{exit !($needUsdg > 0)}"; then
    usdgBal=$(cast call "$USDG_ADDRESS" "balanceOf(address)(uint256)" "$DEPLOYER" --rpc-url "$RPC_URL" | awk '{print $1}')
    usdgHuman=$(cast to-unit "$usdgBal" mwei)  # USDG is 6-decimal
    info "USDG balance: $usdgHuman  (buffer seed needs $needUsdg)"
    if awk "BEGIN{exit !($usdgHuman >= $needUsdg)}"; then
      ok "USDG sufficient for the buffer seed"
    else
      bad "USDG too low: have $usdgHuman, need $needUsdg"
      die "either fund $DEPLOYER with USDG ($USDG_ADDRESS) or set BUFFER_SEED_USDG=0"
    fi
  else
    warn "BUFFER_SEED_USDG=0 — the Buffer launches empty"
    info "monthsOfCoverX100() reads 0 until it is seeded; top it up later with Buffer.topUp()"
  fi

  head_ "Launch parameters"
  # Price the ETH side in dollars so the operator reviews a real FDV rather than
  # a number denominated in ETH.
  local ethUsd
  ethUsd=$(cast call "${ETH_USD_FEED:-0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9}" \
      "latestRoundData()(uint80,int256,uint256,uint256,uint80)" --rpc-url "$RPC_URL" 2>/dev/null \
      | sed -n '2p' | awk '{printf "%.2f", $1/1e8}') || ethUsd=""
  [ -z "$ethUsd" ] && { warn "could not read ETH/USD feed — FDV will print in ETH"; ethUsd=0; }

  eval "$(node script/ticks.js \
      --rwax "$INITIAL_RWAX_AMOUNT" --quote "$INITIAL_QUOTE_AMOUNT" \
      --quote-decimals 18 --quote-usd "$ethUsd" \
      --fee "${LP_FEE_TIER:-3000}" --band "${LP_BAND_PCT:-20}" \
      --rwax-is-token0 true)"
  info "pool          RWAX/WETH @ ${LP_FEE_TIER:-3000}"
  info "RWAX in pool  $RWAX_IN_POOL"
  info "ETH in pool   $QUOTE_IN_POOL   (ETH/USD \$$ethUsd)"
  info "launch price  $PRICE_PER_RWAX $PRICE_UNITS per RWAX"
  info "implied FDV   $IMPLIED_FDV_1B $PRICE_UNITS (against 1B supply)"
  info "range         $RANGE_DESC"

  printf "\n%sPreflight complete. Nothing has been broadcast.%s\n\n" "$G" "$N"
}

# =============================================================================
#  PHASE 1 — DEPLOY
# =============================================================================
phase_deploy() {
  head_ "Phase 1 — deploy contracts"

  if [ -f "$DEPLOYMENT_JSON" ]; then
    warn "$DEPLOYMENT_JSON already exists"
    confirm "This will OVERWRITE the existing deployment record."
  fi

  export USDG_ADDRESS WETH_ADDRESS USDG_USD_FEED UNISWAP_V3_ROUTER UNISWAP_V3_NPM
  export LP_FEE_TIER="${LP_FEE_TIER:-3000}"
  export LP_EMERGENCY_HOURS="${LP_EMERGENCY_HOURS:-72}"
  [ -n "${LP_RECOVERY_RECEIVER:-}" ] && export LP_RECOVERY_RECEIVER || true
  export YIELD_VAULT_ADDRESS="${YIELD_VAULT_ADDRESS:-0x0000000000000000000000000000000000000000}"

  confirm "About to deploy ~19 contracts to chain $CHAIN_ID as $DEPLOYER."
  forge script script/Deploy.s.sol:Deploy "${FORGE_FLAGS[@]}" -vvv

  [ -f "$DEPLOYMENT_JSON" ] || die "Deploy.s.sol did not write $DEPLOYMENT_JSON"
  ok "deployment record: $DEPLOYMENT_JSON"
  node -e "
    const d=require('$DEPLOYMENT_JSON');
    for (const [k,v] of Object.entries(d)) console.log('    '+k.padEnd(20)+v);
  "

  head_ "Post-deploy assertions"
  local rwax gov supply
  rwax=$(node -p "require('$DEPLOYMENT_JSON').rwax")
  gov=$(cast call "$rwax" "governor()(address)" --rpc-url "$RPC_URL")
  supply=$(cast call "$rwax" "totalSupply()(uint256)" --rpc-url "$RPC_URL" | awk '{print $1}')
  lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
  [ "$(lc "$gov")" = "$(lc "$GOVERNOR_ADDRESS")" ] && ok "RWAX.governor == governor" || bad "RWAX.governor is $gov"
  [ "$supply" = "1000000000000000000000000000" ] && ok "RWAX supply == 1B" || bad "RWAX supply is $supply"

  local usdr issuer wl
  usdr=$(node -p "require('$DEPLOYMENT_JSON').usdr")
  issuer=$(node -p "require('$DEPLOYMENT_JSON').issuer")
  wl=$(cast call "$usdr" "isWhitelisted(address)(bool)" "$issuer" --rpc-url "$RPC_URL")
  [ "$wl" = "true" ] && ok "Issuer whitelisted on USDR" || bad "Issuer NOT whitelisted — senior entry is dead"
}

# =============================================================================
#  PHASE 2 — LIQUIDITY
# =============================================================================
phase_liquidity() {
  head_ "Phase 2 — create and seed the RWAX/WETH pool"
  [ -f "$DEPLOYMENT_JSON" ] || die "run 'deploy' first"

  local rwax
  rwax=$(node -p "require('$DEPLOYMENT_JSON').rwax")
  local quoteToken
  quoteToken="${QUOTE_TOKEN:-$WETH_ADDRESS}"
  local rwaxIsToken0
  rwaxIsToken0=$(node -e "
    console.log(BigInt('$rwax') < BigInt('$quoteToken') ? 'true' : 'false')
  ")

  local ethUsd2
  ethUsd2=$(cast call "${ETH_USD_FEED:-0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9}" \
      "latestRoundData()(uint80,int256,uint256,uint256,uint80)" --rpc-url "$RPC_URL" 2>/dev/null \
      | sed -n '2p' | awk '{printf "%.2f", $1/1e8}') || ethUsd2=0
  [ -z "$ethUsd2" ] && ethUsd2=0

  eval "$(node script/ticks.js \
      --rwax "$INITIAL_RWAX_AMOUNT" --quote "$INITIAL_QUOTE_AMOUNT" \
      --quote-decimals 18 --quote-usd "$ethUsd2" \
      --fee "${LP_FEE_TIER:-3000}" --band "${LP_BAND_PCT:-20}" \
      --rwax-is-token0 "$rwaxIsToken0")"

  export TICK_LOWER TICK_UPPER EXPECTED_AMOUNT0 EXPECTED_AMOUNT1
  export QUOTE_TOKEN="$quoteToken"
  export UNISWAP_V3_FACTORY UNISWAP_V3_NPM
  export LP_FEE_TIER="${LP_FEE_TIER:-3000}"
  export INITIAL_RWAX_AMOUNT INITIAL_QUOTE_AMOUNT
  export TWAP_CARDINALITY="${TWAP_CARDINALITY:-120}"

  info "ticks         [$TICK_LOWER, $TICK_UPPER]  ($RANGE_DESC)"
  info "consumed      ${PCT_TOKEN0_USED}% of token0, ${PCT_TOKEN1_USED}% of token1 (remainder is swept back)"
  info "launch price  $PRICE_PER_RWAX $PRICE_UNITS per RWAX"
  info "implied FDV   $IMPLIED_FDV_1B $PRICE_UNITS"

  confirm "About to move $RWAX_IN_POOL RWAX and $QUOTE_IN_POOL ETH (as WETH) into the pool. This is irreversible."
  forge script script/BootstrapLP.s.sol:BootstrapLP "${FORGE_FLAGS[@]}" -vvv

  local pool
  pool=$(node -p "require('$DEPLOYMENT_JSON').poolRwaxQuote")
  ok "pool live: $pool"
  info "explorer: $EXPLORER_URL/address/$pool"
}

# =============================================================================
#  PHASE 3 — CONFIGURE
# =============================================================================
phase_configure() {
  head_ "Phase 3 — basket, TWAP oracle, buffer"
  [ -f "$DEPLOYMENT_JSON" ] || die "run 'deploy' first"

  export UNISWAP_V3_FACTORY
  export LP_FEE_TIER="${LP_FEE_TIER:-3000}"
  export TWAP_CARDINALITY="${TWAP_CARDINALITY:-120}"
  export STOCK_HEARTBEAT="${STOCK_HEARTBEAT:-2700}"
  export WETH_ADDRESS
  export BRIDGE_FEE_TIER="${BRIDGE_FEE_TIER:-100}"
  export BUFFER_SEED_USDG="${BUFFER_SEED_USDG:-0}"
  export RESERVE_RWAX_AMOUNT="${RESERVE_RWAX_AMOUNT:-0}"
  export ENABLE_POKE="${ENABLE_POKE:-false}"
  export STOCK_SPY STOCK_QQQ STOCK_AAPL STOCK_NVDA STOCK_MSFT STOCK_GOOGL STOCK_TSLA STOCK_SLV STOCK_SGOV
  export FEED_SPY FEED_QQQ FEED_AAPL FEED_NVDA FEED_MSFT FEED_GOOGL FEED_TSLA FEED_SLV FEED_SGOV

  confirm "About to register 9 basket equities and configure the oracle."
  forge script script/Configure.s.sol:Configure "${FORGE_FLAGS[@]}" -vvv

  local basket count
  basket=$(node -p "require('$DEPLOYMENT_JSON').stockBasketAdapter")
  count=$(cast call "$basket" "stockCount()(uint256)" --rpc-url "$RPC_URL" | awk '{print $1}')
  [ "$count" = "9" ] && ok "9 equities registered" || warn "stockCount() == $count (expected 9)"
}

# =============================================================================
#  PHASE 4 — VERIFY SOURCE
# =============================================================================
phase_verify() {
  head_ "Phase 4 — source verification on Blockscout"
  [ -f "$DEPLOYMENT_JSON" ] || die "run 'deploy' first"

  local api="${EXPLORER_API_URL:-https://robinhoodchain.blockscout.com/api}"
  info "verifier: blockscout @ $api"

  # foundry.toml's [etherscan] block interpolates ROBINHOOD_EXPLORER_API_URL and
  # ROBINHOOD_ETHERSCAN_KEY. .env.launch calls them EXPLORER_API_URL and
  # ETHERSCAN_API_KEY, so the names never lined up and forge aborted with
  # "environment variable not found" before it ever reached Blockscout — which
  # is why every contract reported "verify failed" for a reason that had
  # nothing to do with verification. Map them here.
  export ROBINHOOD_EXPLORER_API_URL="$api"
  export ROBINHOOD_ETHERSCAN_KEY="${ETHERSCAN_API_KEY:-}"
  export ROBINHOOD_TESTNET_EXPLORER_API_URL="${ROBINHOOD_TESTNET_EXPLORER_API_URL:-$api}"

  # Blockscout sits behind Cloudflare and will 403 a burst. Report it plainly
  # rather than blaming each contract.
  local probe
  probe=$(curl -s -o /dev/null -w "%{http_code}" "$api" || echo 000)
  if [ "$probe" = "403" ] || [ "$probe" = "000" ]; then
    warn "explorer returned HTTP $probe — Cloudflare is blocking us right now"
    info "verification is cosmetic; the protocol is unaffected. Re-run later:"
    info "  ./script/launch.sh verify"
  fi

  # name:path pairs for everything we deployed
  local -a targets=(
    "rwax:src/core/RWAX.sol:RWAX"
    "usdr:src/core/USDR.sol:USDR"
    "sUSDR:src/core/sUSDR.sol:sUSDR"
    "treasury:src/core/Treasury.sol:Treasury"
    "navOracle:src/support/NAVOracle.sol:NAVOracle"
    "buffer:src/support/Buffer.sol:Buffer"
    "stockBasketAdapter:src/support/adapters/StockBasketAdapter.sol:StockBasketAdapter"
    "yieldDistributor:src/engine/YieldDistributor.sol:YieldDistributor"
    "pegController:src/engine/PegController.sol:PegController"
    "juniorATM:src/engine/JuniorATM.sol:JuniorATM"
    "strategicReserve:src/treasury/StrategicReserve.sol:StrategicReserve"
    "feeSplitter:src/periphery/FeeSplitter.sol:FeeSplitter"
    "staking:src/periphery/RWAXStaking.sol:RWAXStaking"
    "liquidityManager:src/periphery/LiquidityManager.sol:LiquidityManager"
    "issuer:src/periphery/Issuer.sol:Issuer"
    "zapper:src/periphery/RWAXZapper.sol:RWAXZapper"
    "usdrZapper:src/periphery/USDRZapper.sol:USDRZapper"
    "twapProvider:src/support/UniswapV3TwapProvider.sol:UniswapV3TwapProvider"
  )

  local okCount=0 failCount=0
  for t in "${targets[@]}"; do
    local key="${t%%:*}" path="${t#*:}"
    local addr
    addr=$(node -p "require('$DEPLOYMENT_JSON')['$key'] || ''")
    if [ -z "$addr" ] || [ "$addr" = "0x0000000000000000000000000000000000000000" ]; then
      info "skip $key (not deployed)"; continue
    fi
    if forge verify-contract "$addr" "$path" \
         --verifier blockscout --verifier-url "$api" \
         --chain-id "$CHAIN_ID" --watch >/dev/null 2>&1; then
      ok "$key  $addr"; okCount=$((okCount+1))
    else
      warn "$key  $addr  (verify failed — retry manually)"; failCount=$((failCount+1))
    fi
  done
  say ""
  info "$okCount verified, $failCount failed"
}

# =============================================================================
#  PHASE 5 — FRONTEND
# =============================================================================
phase_frontend() {
  head_ "Phase 5 — write addresses into the frontend"
  [ -f "$DEPLOYMENT_JSON" ] || die "run 'deploy' first"

  node script/sync-frontend.js "$CHAIN_ID" || die "sync-frontend failed"
  ok "web/lib/addresses.ts updated"

  if [ -d web/node_modules ]; then
    (cd web && npm run typecheck) && ok "frontend typechecks" || warn "frontend typecheck failed"
  else
    info "web/node_modules absent — run 'cd web && npm install' before deploying to Vercel"
  fi
}

# =============================================================================
#  PHASE 6 — SMOKE
# =============================================================================
phase_smoke() {
  head_ "Phase 6 — post-launch smoke test (read-only)"
  [ -f "$DEPLOYMENT_JSON" ] || die "no deployment found"
  node script/smoke.js "$CHAIN_ID"
}

# =============================================================================
case "${1:-preflight}" in
  preflight) phase_preflight ;;
  deploy)    phase_deploy ;;
  liquidity) phase_liquidity ;;
  configure) phase_configure ;;
  verify)    phase_verify ;;
  frontend)  phase_frontend ;;
  smoke)     phase_smoke ;;
  all)
    phase_preflight
    phase_deploy
    phase_liquidity
    phase_configure
    phase_verify
    phase_frontend
    phase_smoke
    head_ "Launch complete"
    say "  Next, and only when you are satisfied the protocol is behaving:"
    say "    1. PegController.setPokeEnabled(true)   (or ENABLE_POKE=true ./script/launch.sh configure)"
    say "    2. LiquidityManager.lockUntil(<now + 90d>)"
    say "    3. Rotate governor to a Safe: RWAX.setGovernor(<safe>)   ← irreversible"
    say ""
    ;;
  *) die "unknown phase '${1}'. See the header of this file for the list." ;;
esac
