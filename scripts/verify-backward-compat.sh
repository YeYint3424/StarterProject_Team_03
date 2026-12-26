#!/usr/bin/env bash
# Lab 4 mandatory evidence: after the EXPAND migration, the PREVIOUS version
# of the application still works on the NEW schema.
#
#   bash scripts/verify-backward-compat.sh staging ghcr.io/<owner>/<repo>@sha256:<OLD digest>
#
# Starts the OLD image next to the running environment - same database, same
# network, same configuration, a different host port - runs the smoke test
# against it, and removes it again.
#
# In staging it also lets the OLD version create one product and checks that
# the CURRENT version can read it - old and new must be able to share the
# database (Session 11). That product (SKU COMPAT-<time>) stays in Staging.
# Set COMPAT_WRITE_PROBE=0 to skip it.
#
# Needs the same variables as deploy.sh: MSSQL_SA_PASSWORD, API_PORT,
# ASPNETCORE_ENVIRONMENT. COMPAT_PORT (default 8089) is the temporary port.
#
# Exit 0 = the old version passed every smoke check on today's schema.
# Exit 1 = it did not: the migration is NOT backward compatible, and a
#          rollback of the image would not bring the system back.
set -euo pipefail
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ENVIRONMENT="${1:-}"
OLD_REF="${2:-}"
COMPAT_PORT="${COMPAT_PORT:-8089}"
COMPOSE_FILE="${COMPOSE_FILE:-deploy/compose.yml}"
SMOKE="${SMOKE:-scripts/smoke-test.sh}"

case "$ENVIRONMENT" in
  staging|production) ;;
  *) echo "usage: verify-backward-compat.sh <staging|production> <OLD image@sha256:digest>" >&2; exit 2 ;;
esac
if ! [[ "$OLD_REF" =~ ^[^@[:space:]]+@sha256:[0-9a-f]{64}$ ]]; then
  echo "FAIL  '$OLD_REF' is not image@sha256:<64 hex> - name the old version by digest." >&2
  exit 1
fi
: "${MSSQL_SA_PASSWORD:?MSSQL_SA_PASSWORD is not set}"
: "${API_PORT:?API_PORT is not set}"
: "${ASPNETCORE_ENVIRONMENT:?ASPNETCORE_ENVIRONMENT is not set}"
[ -f "$COMPOSE_FILE" ] || { echo "FAIL  $COMPOSE_FILE not found - run from the repository root." >&2; exit 1; }
[ -f "$SMOKE" ] || { echo "FAIL  $SMOKE not found." >&2; exit 1; }

PROJECT="devopslab-$ENVIRONMENT"
NAME="$PROJECT-compat-old"
compose() { docker compose -p "$PROJECT" -f "$COMPOSE_FILE" "$@"; }

current_cid="$(compose ps -q api | head -n 1)"
[ -n "$current_cid" ] || { echo "FAIL  $PROJECT is not running - deploy it first." >&2; exit 1; }
current="$(docker inspect --format '{{.Config.Image}}' "$current_cid")"

if [ "$current" = "$OLD_REF" ]; then
  echo "FAIL  that digest is the version running now. Give the digest of the version BEFORE the migration." >&2
  exit 1
fi

cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup

echo "== Backward compatibility on $ENVIRONMENT"
echo "      schema   as migrated for  ${current#*@}"
echo "      old app  ${OLD_REF#*@}"
echo "      port     $COMPAT_PORT (temporary)"

docker pull "$OLD_REF" >/dev/null || { echo "FAIL  cannot pull $OLD_REF" >&2; exit 1; }

# Same service definition, same environment, same network - only the image
# (the OLD digest) and the host port differ.
IMAGE="$OLD_REF" compose run -d --no-deps --name "$NAME" -p "$COMPAT_PORT:8080" api >/dev/null \
  || { echo "FAIL  cannot start the old version" >&2; exit 1; }

fail() {
  echo "---- last 30 log lines of the OLD version ----" >&2
  docker logs --tail 30 "$NAME" >&2 || true
  echo "FAIL  $1" >&2
  echo "      This migration is not backward compatible: an image rollback would not recover the system." >&2
  exit 1
}

OLD_URL="http://localhost:$COMPAT_PORT"
NEW_URL="http://localhost:$API_PORT"

# --- 1. The old version READS the new schema ---------------------------------
echo "-- 1. old version, smoke test (reads)"
bash "$SMOKE" "$OLD_URL" --timeout 120 || fail "the previous version does NOT pass the smoke test on the new schema."

# --- 2. The old version WRITES to the new schema, and the new version reads --
# Staging only: this creates one product (SKU COMPAT-<time>) and leaves it there.
if [ "$ENVIRONMENT" = "staging" ] && [ "${COMPAT_WRITE_PROBE:-1}" = "1" ]; then
  echo "-- 2. old version writes a product; current version reads it back"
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
  [ "$code" = "201" ] || fail "the previous version cannot CREATE a product on the new schema (HTTP $code). A new column that is NOT NULL without a default does this."

  id="$(printf '%s' "$resp" | sed '$d' | python3 -c '
import json, sys
try:
    print(json.load(sys.stdin)["id"])
except Exception:
    print("")
' 2>/dev/null || true)"
  [ -n "$id" ] || fail "the previous version created a product but returned no id."

  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$NEW_URL/api/products/$id" 2>/dev/null || true)"
  [ "$code" = "200" ] || fail "the CURRENT version cannot read a product written by the previous version (HTTP $code). It must tolerate rows where the new column is still empty."
  echo "      created $sku through the old version, read back through the current version"
else
  echo "-- 2. write probe skipped (staging only)"
fi

echo "PASS  the previous version still works on the new schema."
echo "      Rolling the IMAGE back is still possible after this migration."
exit 0
