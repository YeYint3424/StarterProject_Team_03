#!/usr/bin/env bash
# LAYER 2 - an external checker in one file (Session 13).
#
#   export ALERT_WEBHOOK_URL='<your channel webhook>'      # a secret: never committed
#   bash scripts/external-check.sh http://192.168.1.20:8081/healthz/ready --name staging
#
# It knows nothing about the application: no code, no metrics, no log. It
# knocks at the public door every few seconds, like a user, and writes to the
# channel when the door stops answering 200 - and again when it is back.
#
# RUN IT ON ANOTHER MACHINE than the one it watches. On the same machine it
# dies together with what it watches.
#
#   --name TEXT        what to call the target in the message   (default: service)
#   --interval N       seconds between checks                   (default: 10)
#   --fails N          failures IN A ROW before it says DOWN    (default: 3)
#   --timeout N        seconds before a check counts as failed  (default: 5)
#
# Telegram: ALERT_WEBHOOK_URL='https://api.telegram.org/bot<token>/sendMessage'
#           TELEGRAM_CHAT_ID='<chat id>'
set -uo pipefail

usage() { echo "usage: external-check.sh <url> [--name TEXT] [--interval N] [--fails N] [--timeout N]" >&2; exit 2; }

URL="${1:-}"; [ -n "$URL" ] || usage; shift
NAME="service"; INTERVAL=10; FAILS=3; TIMEOUT=5
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case "$1" in
    --name) NAME="$2" ;;
    --interval) INTERVAL="$2" ;;
    --fails) FAILS="$2" ;;
    --timeout) TIMEOUT="$2" ;;
    *) usage ;;
  esac
  shift 2
done
: "${ALERT_WEBHOOK_URL:?export ALERT_WEBHOOK_URL first (your channel webhook - a secret)}"
# The name goes into JSON: keep it harmless.
NAME="$(printf '%s' "$NAME" | tr -cd 'A-Za-z0-9 ._-')"

log() { printf '%s  %s\n' "$(date +%H:%M:%S)" "$1"; }

# 0 = the channel accepted the message. The webhook URL is never printed.
notify() {
  local body code
  if [ -n "${TELEGRAM_CHAT_ID:-}" ]; then
    body="{\"chat_id\":\"$TELEGRAM_CHAT_ID\",\"text\":\"$1\"}"
  else
    body="{\"content\":\"$1\"}"
  fi
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
            -H 'Content-Type: application/json' -d "$body" "$ALERT_WEBHOOK_URL" 2>/dev/null)"
  case "$code" in
    2??) return 0 ;;
    *) log "WARN  the channel answered ${code:-000} - will try again"; return 1 ;;
  esac
}

log "watching $NAME every ${INTERVAL}s: DOWN after $FAILS failures in a row"
state="up"; failed=0; down_since=0; unsent=""
while :; do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" "$URL" 2>/dev/null)"
  now="$(date +%s)"
  if [ "$code" = "200" ]; then
    if [ "$state" = "down" ]; then
      state="up"
      log "UP    after $((now - down_since))s"
      unsent="✅ UP · $NAME · answers again after $((now - down_since))s · external check"
    elif [ "$failed" -gt 0 ]; then
      log "ok    (after $failed failure(s) - below the limit, nobody was told)"
    fi
    failed=0
  else
    failed=$((failed + 1))
    [ "$failed" -eq 1 ] && down_since="$now"
    log "fail  $failed/$FAILS   HTTP ${code:-000}"
    if [ "$state" = "up" ] && [ "$failed" -ge "$FAILS" ]; then
      state="down"
      log "DOWN  $NAME"
      unsent="🔴 DOWN · $NAME · HTTP ${code:-000} · failing for $((now - down_since))s · external check"
    fi
  fi
  if [ -n "$unsent" ] && notify "$unsent"; then unsent=""; log "sent  to the channel"; fi
  sleep "$INTERVAL"
done
