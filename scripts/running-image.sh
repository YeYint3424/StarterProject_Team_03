#!/usr/bin/env bash
# Prints the image reference (image@sha256:...) of the API container that is
# running in an environment right now - or nothing if there is none.
#
#   bash scripts/running-image.sh staging
#
# Deliberately uses `docker ps` and not `docker compose ps`: it must work
# without any of the environment's variables or secrets.
set -euo pipefail
ENVIRONMENT="${1:-}"
case "$ENVIRONMENT" in
  staging|production) ;;
  *) echo "usage: running-image.sh <staging|production>" >&2; exit 2 ;;
esac
cid="$(docker ps -q \
  --filter "label=com.docker.compose.project=devopslab-$ENVIRONMENT" \
  --filter "label=com.docker.compose.service=api" \
  --filter "label=com.docker.compose.oneoff=False" | head -n 1)"
[ -n "$cid" ] || exit 0
docker inspect --format '{{.Config.Image}}' "$cid"
