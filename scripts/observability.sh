#!/usr/bin/env bash
# Start, stop and check the observability stack (Session 12; alerting added in Session 13).
#
#   bash scripts/observability.sh up          # Prometheus, Grafana, Alertmanager
#   bash scripts/observability.sh status      # what Prometheus can reach right now
#   bash scripts/observability.sh check       # are the rules and the alert routing valid? (Session 13)
#   bash scripts/observability.sh reload      # re-read prometheus.yml, the rules, alertmanager.yml
#   bash scripts/observability.sh test-alert  # send ONE harmless message through Alertmanager
#   bash scripts/observability.sh alerts      # what is firing, what is silenced
#   bash scripts/observability.sh silence production 4h "parked: memory"
#   bash scripts/observability.sh down        # stop; the collected data is kept
#
# `up` needs GRAFANA_ADMIN_PASSWORD in the environment (your choice; it is
# written nowhere in the repository).
set -euo pipefail
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

PROJECT="devopslab-observability"
FILE="${OBS_FILE:-docker-compose.observability.yml}"
SECRETS="observability/alertmanager/secrets"
AM="http://localhost:9093"          # as seen from INSIDE the alertmanager container
[ -f "$FILE" ] || { echo "FAIL  $FILE not found - run from the repository root." >&2; exit 1; }
compose() { docker compose -p "$PROJECT" -f "$FILE" "$@"; }

# Prometheus' answer to "which targets can you scrape?", as a small table.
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

# The channel's secret lives in a git-ignored file. Say so early, not at 3 a.m.
secret_check() {
  if [ ! -s "$SECRETS/discord_webhook_url" ] && [ ! -s "$SECRETS/telegram_bot_token" ]; then
    echo "WARN  $SECRETS/ holds no webhook - alerts will fire and reach nobody." >&2
  fi
  if git ls-files "$SECRETS" 2>/dev/null | grep -qv '/\.gitignore$'; then
    echo "FAIL  a file in $SECRETS/ is tracked by git. That secret is burnt: replace the webhook, then git rm --cached." >&2
    return 1
  fi
}

case "${1:-}" in
  up)
    : "${GRAFANA_ADMIN_PASSWORD:?export GRAFANA_ADMIN_PASSWORD first (your choice, not committed anywhere)}"
    for net in devopslab-staging_backend devopslab-production_backend; do
      docker network inspect "$net" >/dev/null 2>&1 \
        || { echo "FAIL  network $net does not exist - deploy that environment once first." >&2; exit 1; }
    done
    secret_check
    compose up -d
    echo
    echo "OK    Prometheus    http://localhost:9090   (alerts: /alerts)"
    echo "OK    Grafana       http://localhost:3000   (admin / your GRAFANA_ADMIN_PASSWORD)"
    echo "OK    Alertmanager  http://localhost:9093"
    echo
    echo "      Give Prometheus 10 seconds, then:  bash scripts/observability.sh status"
    ;;
  status)
    : "${GRAFANA_ADMIN_PASSWORD:=not-needed-to-look}"; export GRAFANA_ADMIN_PASSWORD
    compose ps
    echo
    targets
    echo
    echo "      A colour that is not running shows UP = NO. That is expected:"
    echo "      what matters is that the ACTIVE colour of each environment is up."
    ;;
  check|reload|test-alert|alerts|silence)
    # Compose wants the variable to read the file; these commands do not use it.
    : "${GRAFANA_ADMIN_PASSWORD:=not-needed-here}"; export GRAFANA_ADMIN_PASSWORD
    case "$1" in
      check)
        secret_check
        compose exec -T prometheus promtool check config /etc/prometheus/prometheus.yml
        compose exec -T prometheus promtool test rules /etc/prometheus/tests/alerts_test.yml
        compose exec -T alertmanager amtool check-config /etc/alertmanager/alertmanager.yml
        echo "OK    rules, rule tests and alert routing are valid"
        ;;
      reload)
        for target in "prometheus 9090" "alertmanager 9093"; do
          name="${target% *}"; port="${target#* }"
          if curl -s -f -X POST --max-time 5 "http://localhost:$port/-/reload" >/dev/null; then
            echo "OK    $name re-read its configuration"
          else
            echo "FAIL  $name refused - the OLD configuration is still active. docker logs ${PROJECT}-${name}-1" >&2; exit 1
          fi
        done
        ;;
      test-alert)
        # Ends by itself: a resolved message follows.
        utc() { python3 -c 'import datetime as d, sys; print((d.datetime.now(d.timezone.utc)+d.timedelta(minutes=int(sys.argv[1]))).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$1"; }
        compose exec -T alertmanager amtool alert add TestAlert severity=sev3 environment=staging \
          --annotation='summary="This is a test - nothing is broken"' \
          --annotation='description="If you can read this, Alertmanager reaches the channel."' \
          --annotation='runbook="nothing to do"' \
          --start="$(utc 0)" --end="$(utc 2)" --alertmanager.url="$AM"
        echo "OK    handed to Alertmanager - look at your channel (10-15 s)"
        echo "      nothing there?  docker logs ${PROJECT}-alertmanager-1 --since 2m"
        ;;
      alerts)
        compose exec -T alertmanager amtool alert query --alertmanager.url="$AM"
        echo; echo "Silences:"
        compose exec -T alertmanager amtool silence query --alertmanager.url="$AM"
        ;;
      silence)
        env_name="${2:-}"; duration="${3:-}"; why="${4:-}"
        case "$env_name" in staging|production) ;; *) echo "usage: observability.sh silence <staging|production> <duration, e.g. 4h> \"<why>\"" >&2; exit 2 ;; esac
        if [ -z "$duration" ] || [ -z "$why" ]; then echo "FAIL  a silence needs an end and a reason." >&2; exit 2; fi
        compose exec -T alertmanager amtool silence add environment="$env_name" \
          --duration="$duration" --comment="$why" --author="${USER:-${USERNAME:-operator}}" --alertmanager.url="$AM"
        echo "OK    $env_name is silent for $duration: $why"
        ;;
    esac
    ;;
  down)
    : "${GRAFANA_ADMIN_PASSWORD:=not-needed-here}"; export GRAFANA_ADMIN_PASSWORD
    compose down
    echo "OK    stopped. The data is kept (volumes). To delete it too: docker compose -p $PROJECT -f $FILE down -v"
    ;;
  *)
    echo "usage: observability.sh up|status|check|reload|test-alert|alerts|silence|down" >&2; exit 2 ;;
esac
