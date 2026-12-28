#!/usr/bin/env bash
#
# emergency.sh — stop the protocol taking money, fast.
#
#   ./script/emergency.sh status     # what is live, what is stopped. Signs nothing.
#   ./script/emergency.sh halt       # close every entry point. One command.
#   ./script/emergency.sh resume     # reopen them.
#   ./script/emergency.sh pull-lp    # withdraw the launch liquidity (time-limited!)
#
# DESIGN: halting stops money coming IN. It never blocks money going OUT.
# Selling RWAX, redeeming USDR and unstaking stay open while halted, on purpose
# — a switch that traps users is not a safety measure, it is the incident.
#
# Reads .env.launch and deployments/<chainId>.json, same as launch.sh.
#
set -euo pipefail
export LC_ALL=C LC_NUMERIC=C

cd "$(dirname "$0")/.."
ROOT="$PWD"

if [ -t 1 ]; then
  B=$'\033[1m'; R=$'\033[31m'; G=$'\033[32m'; Y=$'\033[33m'; D=$'\033[2m'; N=$'\033[0m'
else
  B=""; R=""; G=""; Y=""; D=""; N=""
fi
head_() { printf "\n%s%s%s\n%s\n" "$B" "$*" "$N" "$(printf '─%.0s' $(seq 1 ${#1}))"; }
ok()   { printf "  %s✓%s %s\n" "$G" "$N" "$*"; }
bad()  { printf "  %s✗%s %s\n" "$R" "$N" "$*"; }
warn() { printf "  %s!%s %s\n" "$Y" "$N" "$*"; }
info() { printf "  %s%s%s\n" "$D" "$*" "$N"; }
die()  { printf "\n%serror:%s %s\n\n" "$R" "$N" "$*" >&2; exit 1; }

ENV_FILE="${ENV_FILE:-.env.launch}"
[ -f "$ENV_FILE" ] || die "$ENV_FILE not found."
set -a; source "$ENV_FILE"; set +a
: "${RPC_URL:?RPC_URL missing}"; : "${CHAIN_ID:?CHAIN_ID missing}"
: "${DEPLOYER_PRIVATE_KEY:?DEPLOYER_PRIVATE_KEY missing}"

DEP="$ROOT/deployments/$CHAIN_ID.json"
[ -f "$DEP" ] || die "no deployment record at $DEP"
j() { node -p "require('$DEP')['$1'] || ''"; }

ZAPPER=$(j zapper); USDR_ZAPPER=$(j usdrZapper); ISSUER=$(j issuer)
ATM=$(j juniorATM); USDR=$(j usdr); LM=$(j liquidityManager); RESERVE=$(j strategicReserve)

SEND=(--rpc-url "$RPC_URL" --private-key "$DEPLOYER_PRIVATE_KEY")
[ "${LAUNCH_LEGACY_TX:-0}" = "1" ] && SEND+=(--legacy)
CALL=(--rpc-url "$RPC_URL")

# Best-effort: report rather than abort, so one failing lever never stops the rest.
try_send() {
  local label="$1"; shift
  if cast send "$@" "${SEND[@]}" >/dev/null 2>&1; then ok "$label"; else bad "$label — FAILED, do it manually"; fi
}

paused() { cast call "$1" "paused()(bool)" "${CALL[@]}" 2>/dev/null | tr -d '\n' || echo "?"; }

cmd_status() {
  head_ "Entry points"
  info "RWAXZapper  $ZAPPER"
  [ -n "$ZAPPER" ] && { [ "$(paused "$ZAPPER")" = "true" ] && ok "junior buys HALTED" || warn "junior buys OPEN"; }
  info "USDRZapper  $USDR_ZAPPER"
  [ -n "$USDR_ZAPPER" ] && { [ "$(paused "$USDR_ZAPPER")" = "true" ] && ok "senior deposits HALTED" || warn "senior deposits OPEN"; }
  info "Issuer      $ISSUER"
  [ -n "$ISSUER" ] && { [ "$(paused "$ISSUER")" = "true" ] && ok "issuer HALTED" || warn "issuer OPEN"; }

  head_ "Junior ATM"
  local cap; cap=$(cast call "$ATM" "epochIssueCap()(uint256)" "${CALL[@]}" 2>/dev/null | awk '{print $1}')
  [ "$cap" = "0" ] && ok "ATM issuance capped at 0" || warn "ATM can still issue (cap $cap)"

  head_ "Launch liquidity"
  local locked deadline now
  locked=$(cast call "$LM" "lockedUntil()(uint64)" "${CALL[@]}" 2>/dev/null | awk '{print $1}')
  deadline=$(cast call "$LM" "mustLockBy()(uint64)" "${CALL[@]}" 2>/dev/null | awk '{print $1}')
  now=$(date +%s)
  info "recoveryReceiver: $(cast call "$LM" "recoveryReceiver()(address)" "${CALL[@]}" 2>/dev/null)"
  if [ "${locked:-0}" != "0" ]; then
    ok "LP LOCKED until $locked — emergency withdrawal is permanently dead"
  elif [ -n "$deadline" ] && [ "$now" -lt "$deadline" ]; then
    local left=$(( (deadline - now) / 60 ))
    warn "emergency withdrawal available for another ${left} minutes"
  else
    bad "emergency window CLOSED and LP not locked — pull-lp will revert"
  fi

  head_ "Exits (these must always read OPEN)"
  info "Selling RWAX, redeeming USDR/sUSDR and unstaking are never gated by a"
  info "pause. If any of them stops working, that is a bug, not a safety state."
  echo
}

cmd_halt() {
  head_ "HALT — closing every entry point"
  warn "Exits stay open. Users can still sell, redeem and unstake."
  echo
  [ -n "$ZAPPER" ]      && try_send "RWAXZapper.pause()  — no more RWAX buys"        "$ZAPPER" "pause()"
  [ -n "$USDR_ZAPPER" ] && try_send "USDRZapper.pause()  — no more ETH deposits"     "$USDR_ZAPPER" "pause()"
  [ -n "$ISSUER" ]      && try_send "Issuer.pause()      — no more USDG deposits"    "$ISSUER" "pause()"
  [ -n "$ATM" ]         && try_send "JuniorATM cap -> 0  — no more protocol issuance" "$ATM" "setEpochIssueCap(uint256)" "0"
  echo
  info "Still open on purpose: sellForETH, zapOutToETH, zapOutSharesToETH, unstake, exit."
  info "If the incident needs deposits stopped at the token level as well:"
  info "  cast send $USDR 'setWhitelist(address,bool)' $USDR_ZAPPER false --rpc-url \$RPC_URL --private-key \$KEY"
  info "  (redemption is denylist-gated, not whitelist-gated, so exits survive it)"
  echo
  cmd_status
}

cmd_resume() {
  head_ "RESUME — reopening entry points"
  [ -n "$ZAPPER" ]      && try_send "RWAXZapper.unpause()" "$ZAPPER" "unpause()"
  [ -n "$USDR_ZAPPER" ] && try_send "USDRZapper.unpause()" "$USDR_ZAPPER" "unpause()"
  [ -n "$ISSUER" ]      && try_send "Issuer.unpause()"     "$ISSUER" "unpause()"
  warn "JuniorATM cap is NOT restored automatically — set it deliberately:"
  info "  cast send $ATM 'setEpochIssueCap(uint256)' <cap> --rpc-url \$RPC_URL --private-key \$KEY"
  echo
  cmd_status
}

cmd_pull_lp() {
  head_ "PULL LIQUIDITY"
  local rcv; rcv=$(cast call "$LM" "recoveryReceiver()(address)" "${CALL[@]}" 2>/dev/null)
  warn "Funds go to recoveryReceiver, which is IMMUTABLE: $rcv"
  lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
  if [ "$(lc "$rcv")" = "$(lc "$RESERVE")" ]; then
    warn "That is the StrategicReserve, NOT your wallet. Getting them out of there"
    warn "is a 2-day timelocked proposal, capped at 10% of balance per action."
  fi
  info "This also cannot be undone: the position is closed, not paused."
  echo
  if [ "${EMERGENCY_YES:-0}" != "1" ]; then
    read -r -p "  type 'pull' to withdraw the launch liquidity: " reply
    [ "$reply" = "pull" ] || die "aborted"
  fi
  # a0Min/a1Min are 0: this is a rescue, not a trade — taking whatever the pool
  # returns beats reverting on a slippage bound while an incident is running.
  try_send "emergencyRemoveLiquidity()" "$LM" \
    "emergencyRemoveLiquidity(uint256,uint256,uint256)" "0" "0" "$(( $(date +%s) + 1200 ))"
  echo
  cmd_status
}

case "${1:-status}" in
  status)  cmd_status ;;
  halt)    cmd_halt ;;
  resume)  cmd_resume ;;
  pull-lp) cmd_pull_lp ;;
  *) die "unknown command '${1}'. Use: status | halt | resume | pull-lp" ;;
esac
