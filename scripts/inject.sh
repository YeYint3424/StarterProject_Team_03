#!/usr/bin/env bash
# Break STAGING on purpose, one known way at a time (Session 13).
#
#   bash scripts/inject.sh staging errors        # break it
#   bash scripts/inject.sh staging heal          # put everything back
#
#   db-down      stop the database container
#   app-down     kill BOTH colours
#   active-down  kill only the colour that is serving; the standby lives on
#   proxy-down   stop the proxy - the public door
#   errors       the active colour answers 500 to every /api request (health stays green)
#   heal         undo everything above
#
#   QUIET=1      say only the time, not what was broken (cross drill)
#
# STAGING ONLY. Needs the same variables as deploy.sh:
#   MSSQL_SA_PASSWORD   API_PORT   ASPNETCORE_ENVIRONMENT
#
# `heal` is for clearing up AFTER a drill. It is not a recovery procedure and
# must not appear in RUNBOOK.md: in a real incident there is no heal button.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
. "$HERE/bluegreen.sh"

usage() { echo "usage: inject.sh staging <db-down|app-down|active-down|proxy-down|errors|heal>" >&2; exit 2; }

[ "${1:-}" = "staging" ] || { echo "FAIL  drills run on staging only" >&2; usage; }
FAULT="${2:-}"
case "$FAULT" in db-down|app-down|active-down|proxy-down|errors|heal) ;; *) usage ;; esac
[ -z "${GITHUB_ACTIONS:-}" ] || { echo "FAIL  by hand only, never in the pipeline" >&2; exit 1; }

bg_init staging

must_cid() {
  local cid
  cid="$(bg_cid "$1" "${2:-}")"
  [ -n "$cid" ] || { echo "FAIL  $1 is not running in staging" >&2; exit 1; }
  echo "$cid"
}

# A container that was started again may have a new address. Nginx looked the
# name up when it loaded its configuration - make it look again.
reload_proxy() {
  local cid
  cid="$(bg_cid proxy)"
  [ -z "$cid" ] || docker exec "$cid" nginx -s reload >/dev/null 2>&1 || true
}

injected() {
  if [ "${QUIET:-0}" = "1" ]; then echo "INJECTED  $(date +%H:%M:%S)   (start the clock)"
  else echo "INJECTED  $(date +%H:%M:%S)   $FAULT"; fi
}

case "$FAULT" in
  db-down)
    cid="$(must_cid sqlserver)"
    injected; docker stop "$cid" >/dev/null ;;
  app-down)
    blue="$(bg_cid api-blue)"; green="$(bg_cid api-green)"
    [ -n "$blue$green" ] || { echo "FAIL  no colour is running in staging" >&2; exit 1; }
    injected
    # shellcheck disable=SC2086  # one or two ids
    docker kill $blue $green >/dev/null ;;
  active-down)
    active="$(bg_active)"; [ -n "$active" ] || { echo "FAIL  no active colour" >&2; exit 1; }
    cid="$(must_cid "api-$active")"
    injected; docker kill "$cid" >/dev/null ;;
  proxy-down)
    cid="$(must_cid proxy)"
    injected; docker stop "$cid" >/dev/null ;;
  errors)
    active="$(bg_active)"; [ -n "$active" ] || { echo "FAIL  no active colour" >&2; exit 1; }
    if [ "$active" = "blue" ]; then export CHAOS_PERCENT_BLUE=100; else export CHAOS_PERCENT_GREEN=100; fi
    bg_start "$active" "$(bg_image "$active")" >/dev/null 2>&1
    bg_wait_ready "$active" 120 || { echo "FAIL  $active did not come back" >&2; exit 1; }
    reload_proxy
    injected ;;
  heal)
    echo "      database";  bg_compose up -d --wait sqlserver >/dev/null 2>&1
    for colour in blue green; do
      image="$(bg_image "$colour")"
      if [ -z "$image" ]; then continue; fi
      echo "      $colour";  bg_start "$colour" "$image" >/dev/null 2>&1
      bg_wait_ready "$colour" 180 || { echo "FAIL  $colour is not ready - docker logs $(bg_cid "api-$colour" all)" >&2; exit 1; }
    done
    echo "      proxy"
    cid="$(bg_cid proxy)"
    if [ -n "$cid" ]; then reload_proxy; else docker start "$(must_cid proxy all)" >/dev/null; fi
    sleep 2
    bg_status ;;
esac
