#!/usr/bin/env bash
# Read and filter the application's JSON logs in one environment (Session 12).
#   bash scripts/logs.sh staging [--since 10m] [--id ID] [--status 5xx] [--level Error] [--endpoint E] [--raw] [--json]
set -euo pipefail
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ENVIRONMENT="${1:-}"
case "$ENVIRONMENT" in
  staging|production) shift ;;
  *) echo "usage: logs.sh <staging|production> [--since 10m] [--id ID] [--status 500|5xx] [--level L] [--endpoint E] [--raw]" >&2; exit 2 ;;
esac

SINCE="10m"
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --since) SINCE="${2:?--since needs a value, e.g. 30m}"; shift 2 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT="devopslab-$ENVIRONMENT"

found=0
{
  for colour in blue green; do
    cid="$(docker ps -aq \
      --filter "label=com.docker.compose.project=$PROJECT" \
      --filter "label=com.docker.compose.service=api-$colour" \
      --filter "label=com.docker.compose.oneoff=False" | head -n 1)"
    [ -n "$cid" ] || continue
    found=1
    docker logs --since "$SINCE" "$cid" 2>&1 || true
  done
  [ "$found" = 1 ] || echo "WARN  no api-blue or api-green container in $PROJECT" >&2
} | python3 "$HERE/logq.py" ${ARGS[@]+"${ARGS[@]}"}