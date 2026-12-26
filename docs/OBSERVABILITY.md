# Observability

What the system tells us, where to look, and what must never be in it.

## Logs

Every line is one JSON object on the container's standard output. Fields on every request line:
`timestamp`, `level`, `message`, `service`, `version`, `environment`, `colour`, `correlationId`,
`endpoint`, `statusCode`, `durationMs`.

| I want to | Command |
|---|---|
| Read both colours, last 10 minutes | `bash scripts/logs.sh staging` |
| Follow **one** request | `bash scripts/logs.sh staging --id <X-Correlation-ID>` |
| See only server errors | `bash scripts/logs.sh staging --status 5xx --since 1h` |
| Filter by endpoint | `bash scripts/logs.sh staging --endpoint "/api/products/{id:guid}"` |

Every response carries the header `X-Correlation-ID`. The same value is `traceId` in an error body and
`correlationId` in the log. An id sent by the caller is kept only if it is 8-64 harmless characters.

### Never in a log

Passwords, connection strings, tokens, webhook URLs, whole request objects (`{@Request}`), names, e-mail
addresses, phone numbers. Log an id instead. Review on the running system:

```bash
bash scripts/logs.sh staging --raw --since 1h | grep -i -E 'password|pwd=|secret|token' || echo "nothing found"
```

## Metrics

Each colour serves `/metrics` on the internal network only; through the public port it answers 404.
Prometheus: http://localhost:9090

| Golden Signal | Query (Staging) | Answers |
|---|---|---|
| Traffic | `sum by (colour) (rate(http_requests_received_total{environment="staging",endpoint=~"/api.*"}[1m]))` | How many requests per second, and which colour serves them? |
| Errors | `sum(rate(http_requests_received_total{environment="staging",endpoint=~"/api.*",code=~"5.."}[1m])) / sum(rate(http_requests_received_total{environment="staging",endpoint=~"/api.*"}[1m]))` | What share of requests fails? |
| Latency | `histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{environment="staging",endpoint=~"/api.*"}[1m])))` | How long do the slowest 5% wait? |
| Saturation | `sum by (colour) (http_requests_in_progress{environment="staging"})` | How much work is in progress at once? |

`devopslab_build_info` shows which version each colour runs.
`devopslab_business_rule_violations_total` counts rejected requests by rule code.

Labels must have few values. Never use an id, a user or an error message as a label.

## Dashboard

Grafana: http://localhost:3000, *DevOpsLab - Golden Signals*. It is the file
`observability/grafana/dashboards/golden-signals.json`: change it in Grafana, export it, commit it.

The first row answers in 10 seconds: is it broken, is it slow, is there traffic, which colour is serving.

## Start and stop

```bash
export GRAFANA_ADMIN_PASSWORD='<your choice, never committed>'
bash scripts/observability.sh up
bash scripts/observability.sh status
```
