#!/usr/bin/env bash
# Run ONE query against the database of a deployed environment on this machine.
#
#   bash scripts/db-query.sh staging "SELECT COUNT(*) FROM Products"
#
# For looking, and for the deliberate-failure experiments in the lab guide.
# The password never leaves the database container: the query runs inside it.
# Schema changes do NOT go through here - they go through migrations.
set -euo pipefail
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ENVIRONMENT="${1:-}"
QUERY="${2:-}"
DATABASE="${DATABASE:-DevOpsLab}"

case "$ENVIRONMENT" in
  staging|production) ;;
  *) echo "usage: db-query.sh <staging|production> \"<sql>\"" >&2; exit 2 ;;
esac
[ -n "$QUERY" ] || { echo "usage: db-query.sh <staging|production> \"<sql>\"" >&2; exit 2; }

cid="$(docker ps -q \
  --filter "label=com.docker.compose.project=devopslab-$ENVIRONMENT" \
  --filter "label=com.docker.compose.service=sqlserver" | head -n 1)"
[ -n "$cid" ] || { echo "FAIL  no database container is running for $ENVIRONMENT" >&2; exit 1; }

# shellcheck disable=SC2016  # expanded by the shell INSIDE the container
docker exec "$cid" bash -c \
  '/opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -W -d "$0" -Q "$1"' \
  "$DATABASE" "$QUERY"
