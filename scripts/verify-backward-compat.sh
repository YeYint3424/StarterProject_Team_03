#!/usr/bin/env bash
# Is rolling back still possible? (Session 10's proof, Blue-Green edition.)
#
#   bash scripts/verify-backward-compat.sh staging
#
# After a Blue-Green release the PREVIOUS version is not gone: it is the
# standby colour, still running, on the SAME database. So no extra container
# is needed any more - this script simply checks the two colours against each
# other:
#
#   1. the previous version (standby) passes the smoke test on today's schema
#   2. staging only: the previous version CREATES a product, and the current
#      version (active) reads it back - old and new really share the database
#
# Exit 0 = PASS, or nothing to compare (no standby yet / same image).
# Exit 1 = the previous version does not work: switching back would NOT recover.
#
# Needs: MSSQL_SA_PASSWORD, API_PORT, ASPNETCORE_ENVIRONMENT.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/bluegreen.sh
. "$HERE/bluegreen.sh"

SMOKE="${SMOKE:-$HERE/smoke-test.sh}"
[ -n "${1:-}" ] || { echo "usage: verify-backward-compat.sh <staging|production>" >&2; exit 2; }
bg_init "$1"
[ -f "$SMOKE" ] || { echo "FAIL  $SMOKE not found." >&2; exit 1; }

ACTIVE="$(bg_active)"
[ -n "$ACTIVE" ] || { echo "SKIP  $ENVIRONMENT has no Blue-Green release yet - nothing to compare."; exit 0; }
STANDBY="$(bg_other "$ACTIVE")"
if [ -z "$(bg_cid "api-$STANDBY")" ]; then
  echo "SKIP  no standby colour is running in $ENVIRONMENT - there is no previous version to check."
  exit 0
fi

OLD_IMAGE="$(bg_image "$STANDBY")"; NEW_IMAGE="$(bg_image "$ACTIVE")"
OLD_URL="$(bg_url "$STANDBY")";     NEW_URL="$(bg_url "$ACTIVE")"

echo "== Backward compatibility on $ENVIRONMENT"
echo "      current   $ACTIVE   ${NEW_IMAGE#*@}"
echo "      previous  $STANDBY  ${OLD_IMAGE#*@}   (the way back)"
if [ "$OLD_IMAGE" = "$NEW_IMAGE" ]; then
  echo "SKIP  both colours run the same image - nothing to compare."
  exit 0
fi

fail() {
  echo "---- last 30 log lines of the PREVIOUS version ($STANDBY) ----" >&2
  docker logs --tail 30 "$(bg_cid "api-$STANDBY")" >&2 2>/dev/null || true
  echo "FAIL  $1" >&2
  echo "      Switching back to $STANDBY would NOT recover the system." >&2
  exit 1
}

echo "-- 1. previous version, smoke test (reads)"
bash "$SMOKE" "$OLD_URL" --timeout 60 || fail "the previous version does NOT pass the smoke test on the current schema."

if [ "$ENVIRONMENT" = "staging" ] && [ "${COMPAT_WRITE_PROBE:-1}" = "1" ]; then
  echo "-- 2. previous version writes a product; current version reads it back"
  category="$(curl -s --max-time 10 "$OLD_URL/api/products" | python3 -c '
import json, sys
try:
    print(json.load(sys.stdin)["items"][0]["categoryId"])
except Exception:
    print("")
' 2>/dev/null || true)"
  [ -n "$category" ] || fail "cannot read a category id through the previous version."

  sku="COMPAT-$(date +%s)"
  resp="$(curl -s -w '\n%{http_code}' --max-time 10 -X POST "$OLD_URL/api/products" \
            -H 'Content-Type: application/json' \
            -d "{\"categoryId\":\"$category\",\"sku\":\"$sku\",\"name\":\"Backward compatibility probe\",\"price\":1.00,\"stockQuantity\":1}" \
          2>/dev/null || true)"
  code="$(printf '%s' "$resp" | tail -n 1)"
  [ "$code" = "201" ] || fail "the previous version cannot CREATE a product on the current schema (HTTP $code)."

  id="$(printf '%s' "$resp" | sed '$d' | python3 -c '
import json, sys
try:
    print(json.load(sys.stdin)["id"])
except Exception:
    print("")
' 2>/dev/null || true)"
  [ -n "$id" ] || fail "the previous version created a product but returned no id."

  code="$(bg_http "$NEW_URL/api/products/$id" 10)"
  [ "$code" = "200" ] || fail "the CURRENT version cannot read a product written by the previous version (HTTP $code)."
  echo "      created $sku through $STANDBY, read back through $ACTIVE"
else
  echo "-- 2. write probe skipped (staging only)"
fi

echo "PASS  the previous version still works next to the current one."
echo "      Rollback is one command:  bash scripts/bluegreen.sh switch $ENVIRONMENT $STANDBY"
