#!/usr/bin/env bash
# Deploy ONE image, by digest, to ONE environment on this machine.
#
#   bash scripts/deploy.sh staging ghcr.io/<owner>/<repo>@sha256:<digest>
#
# Reads from the environment (the deploy job gets them from the GitHub
# Environment - never from a file in the repository):
#   MSSQL_SA_PASSWORD        secret
#   API_PORT                 variable   8081 staging, 8082 production
#   ASPNETCORE_ENVIRONMENT   variable   Staging | Production
#
# Exit code 0 only when the requested digest is running AND ready.
# Anything else is non-zero, and the pipeline stops.
set -euo pipefail

# Git Bash on Windows rewrites arguments that look like Unix paths
# ("/app/x" becomes "C:/Program Files/Git/app/x"). Switch that off.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ENVIRONMENT="${1:-}"
IMAGE_REF="${2:-}"
READY_TIMEOUT="${READY_TIMEOUT:-180}"
COMPOSE_FILE="${COMPOSE_FILE:-deploy/compose.yml}"

say()  { printf '\n== %s\n' "$1"; }
ok()   { printf 'OK    %s\n' "$1"; }
die()  { printf 'FAIL  %s\n' "$1" >&2; exit 1; }

# --- 0. Refuse anything that is not exactly what we promote -----------------
case "$ENVIRONMENT" in
  staging|production) ;;
  *) echo "usage: deploy.sh <staging|production> <image@sha256:digest>" >&2; exit 2 ;;
esac

if ! [[ "$IMAGE_REF" =~ ^[^@[:space:]]+@sha256:[0-9a-f]{64}$ ]]; then
  die "'$IMAGE_REF' is not image@sha256:<64 hex>. Deploy by digest, never by tag."
fi

: "${MSSQL_SA_PASSWORD:?MSSQL_SA_PASSWORD is not set (environment secret)}"
: "${API_PORT:?API_PORT is not set (environment variable)}"
: "${ASPNETCORE_ENVIRONMENT:?ASPNETCORE_ENVIRONMENT is not set (environment variable)}"
[ -f "$COMPOSE_FILE" ] || die "$COMPOSE_FILE not found - run from the repository root."

PROJECT="devopslab-$ENVIRONMENT"
BASE_URL="http://localhost:$API_PORT"
export IMAGE="$IMAGE_REF"

compose() { docker compose -p "$PROJECT" -f "$COMPOSE_FILE" "$@"; }

say "Deploying to $ENVIRONMENT"
echo "      image    $IMAGE_REF"
echo "      project  $PROJECT"
echo "      url      $BASE_URL"

# --- 1. Pull exactly these bytes --------------------------------------------
say "1. Pull by digest"
docker pull "$IMAGE_REF" >/dev/null || die "cannot pull $IMAGE_REF - is the package public?"
ok "pulled"

# --- 2. Start (or replace) the environment -----------------------------------
say "2. Start $PROJECT"
compose up -d --remove-orphans || die "docker compose up failed"
ok "containers started"

# --- 3. Wait for READINESS - poll, never sleep a fixed time ------------------
say "3. Wait for $BASE_URL/healthz/ready (up to ${READY_TIMEOUT}s)"
deadline=$(( $(date +%s) + READY_TIMEOUT ))
ready=0
while [ "$(date +%s)" -lt "$deadline" ]; do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$BASE_URL/healthz/ready" 2>/dev/null || true)"
  if [ "$code" = "200" ]; then ready=1; break; fi
  sleep 3
done
if [ "$ready" -ne 1 ]; then
  echo "---- last 40 log lines of the api container ----" >&2
  compose logs --tail 40 api >&2 || true
  die "$ENVIRONMENT did not become ready within ${READY_TIMEOUT}s"
fi
ok "ready"

# --- 4. Prove the thing that is running is the thing we asked for ------------
say "4. Verify the running image"
cid="$(compose ps -q api | head -n 1)"
[ -n "$cid" ] || die "no api container in project $PROJECT"
running="$(docker inspect --format '{{.Config.Image}}' "$cid")"
[ "$running" = "$IMAGE_REF" ] || die "running '$running', expected '$IMAGE_REF'"
ok "running $running"

say "DEPLOYED  $ENVIRONMENT  ${IMAGE_REF#*@}"
