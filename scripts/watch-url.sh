#!/usr/bin/env bash
# Watch one URL, once a second, and count what a user would have seen.
#
#   bash scripts/watch-url.sh http://localhost:8081/healthz/ready
#
# Start it in a second terminal BEFORE a deployment. Stop it with Ctrl+C when
# the deployment is finished: it prints how many requests failed.
# That number is your deployment's downtime - Session 11 is about making it 0.
set -uo pipefail

URL="${1:-}"
[ -n "$URL" ] || { echo "usage: watch-url.sh <url> [seconds]"; exit 2; }
LIMIT="${2:-0}"          # 0 = until Ctrl+C

total=0; failed=0; first_fail=""; last_fail=""
report() {
  printf '\n%d request(s), %d failed' "$total" "$failed"
  [ "$failed" -gt 0 ] && printf ' (first %s, last %s)' "$first_fail" "$last_fail"
  printf '\n'
  exit 0
}
trap report INT TERM

while :; do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "$URL" 2>/dev/null || true)"
  [ -n "$code" ] || code="000"
  now="$(date +%H:%M:%S)"
  total=$((total + 1))
  if [ "$code" = "200" ]; then
    printf '%s  %s\n' "$now" "$code"
  else
    failed=$((failed + 1)); [ -n "$first_fail" ] || first_fail="$now"; last_fail="$now"
    printf '%s  %s  <-- a user would have seen an error\n' "$now" "$code"
  fi
  if [ "$LIMIT" -gt 0 ] && [ "$total" -ge "$LIMIT" ]; then report; fi
  sleep 1
done
