#!/usr/bin/env bash
# Start, stop and check the observability stack (Session 12).
#   bash scripts/observability.sh up|status|reload|down
set -euo pipefail
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

PROJECT="devopslab-observability"
FILE="${OBS_FILE:-docker-compose.observability.yml}"
[ -f "$FILE" ] || { echo "FAIL  $FILE not found - run from the repository root." >&2; exit 1; }
compose() { docker compose -p "$PROJECT" -f "$FILE" "$@"; }

targets() {
  curl -s --max-time 5 "http://localhost:9090/api/v1/targets?state=active" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)["data"]["activeTargets"]
except Exception:
    print("      (Prometheus is not answering on http://localhost:9090)")
    sys.exit(0)
rows = sorted(data, key=lambda t: (t["labels"].get("job", ""), t["labels"].get("environment", ""), t["labels"].get("colour", "")))
print("      %-15s %-12s %-7s %-6s %s" % ("JOB", "ENVIRONMENT", "COLOUR", "UP", "LAST ERROR"))
for t in rows:
    l = t["labels"]
    print("      %-15s %-12s %-7s %-6s %s" % (l.get("job", ""), l.get("environment", "-"), l.get("colour", "-"),
          "yes" if t["health"] == "up" else "NO", (t.get("lastError") or "")[:60]))
'
}

case "${1:-}" in
  up)
    : "${GRAFANA_ADMIN_PASSWORD:?export GRAFANA_ADMIN_PASSWORD first (your choice, not committed anywhere)}"
    for net in devopslab-staging_backend devopslab-production_backend; do
      docker network inspect "$net" >/dev/null 2>&1 \
        || { echo "FAIL  network $net does not exist - deploy that environment once first." >&2; exit 1; }
    done
    compose up -d
    echo
    echo "OK    Prometheus    http://localhost:9090"
    echo "OK    Grafana       http://localhost:3000   (admin / your GRAFANA_ADMIN_PASSWORD)"
    echo "OK    Alertmanager  http://localhost:9093"
    echo
    echo "      Give Prometheus 10 seconds, then:  bash scripts/observability.sh status"
    ;;
  status)
    compose ps
    echo
    targets
    echo
    echo "      A colour that is not running shows UP = NO. That is expected:"
    echo "      what matters is that the ACTIVE colour of each environment is up."
    ;;
  reload)
    if curl -s -f -X POST --max-time 5 http://localhost:9090/-/reload >/dev/null; then
      echo "OK    Prometheus re-read its configuration"
    else
      echo "FAIL  reload refused - check: docker logs ${PROJECT}-prometheus-1" >&2; exit 1
    fi
    ;;
  down)
    compose down
    echo "OK    stopped. The data is kept (volumes). To delete it too: docker compose -p $PROJECT -f $FILE down -v"
    ;;
  *)
    echo "usage: observability.sh up|status|reload|down" >&2; exit 2 ;;
esac