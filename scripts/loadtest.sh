#!/usr/bin/env bash
# Constant load on one environment, through the proxy, with k6 (Session 11).
#
#   bash scripts/loadtest.sh staging            # 20 requests/s for 120 s
#   bash scripts/loadtest.sh staging 180s 30    # duration, requests per second
#
# k6 runs as a container on the environment's own network and calls
# http://proxy - exactly the door the users use. Nothing to install.
#
# Start it in a second terminal, THEN release. It prints, and its exit code says:
#   0   not one failed request
#   99  at least one request failed (a k6 threshold was crossed)
set -euo pipefail
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ENVIRONMENT="${1:-}"
DURATION="${2:-120s}"
RATE="${3:-20}"
SCRIPT="${LOADTEST_SCRIPT:-deploy/loadtest.js}"
K6_IMAGE="${K6_IMAGE:-grafana/k6:latest}"

case "$ENVIRONMENT" in
  staging|production) ;;
  *) echo "usage: loadtest.sh <staging|production> [duration, e.g. 120s] [requests per second]" >&2; exit 2 ;;
esac
[ -f "$SCRIPT" ] || { echo "FAIL  $SCRIPT not found - run from the repository root." >&2; exit 1; }

PROJECT="devopslab-$ENVIRONMENT"
proxy="$(docker ps -q \
  --filter "label=com.docker.compose.project=$PROJECT" \
  --filter "label=com.docker.compose.service=proxy" | head -n 1)"
[ -n "$proxy" ] || { echo "FAIL  no proxy is running in $ENVIRONMENT - do a Blue-Green release first." >&2; exit 1; }

echo "== Load on $ENVIRONMENT: $RATE requests/s for $DURATION, through the proxy"
docker run --rm -i --network "${PROJECT}_backend" \
  -e BASE_URL="http://proxy" -e DURATION="$DURATION" -e RATE="$RATE" \
  "$K6_IMAGE" run - < "$SCRIPT"
