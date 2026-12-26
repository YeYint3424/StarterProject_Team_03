# Service Level Objectives - DevOpsLab (Team 03, Lifecycle)

> **DRAFT.** The percentages are a proposal. The team must agree on them, and fill every `TODO`, before this is merged.

**Service:** Production API, as the user sees it · **Window:** 30 days, rolling
**Published:** TODO · **Agreed by:** TODO · **Review:** after every postmortem

## 1. The promise

| # | SLI: what we measure | SLO: what we promise | Error budget (30 days) |
|---|---|---|---|
| 1 | **Availability**: share of `/api` requests not answered 5xx | 99% (proposal) | 1% of requests = 7 h 12 min of total outage |
| 2 | **Latency**: share of `/api` requests answered in under 512 ms | 95% (proposal) | 5% of requests |
| 3 | **Our track**: share of TODO (Lifecycle endpoint, feature brief section 4) answered without a 5xx **and** in under 256 ms | TODO | TODO |

A 4xx is **not** a failure: the service answered correctly that the request was wrong.
The brief says 300 ms; Prometheus counts only at bucket edges, so we use 256 ms, a little stricter.

## 2. Why these numbers

**Why not higher?** One machine, one database, and nobody on call at night. 99.99% allows 4.3 minutes in
30 days: one incident that waits for a person to wake up already breaks it.

**Why not lower?** TODO - what would our users notice?

**Our own measurement.** One incident costs: alert after TODO s + a person reacts after TODO min + repair TODO min.

## 3. The queries

```promql
# 1. Availability
sum(increase(http_requests_received_total{environment="production",endpoint=~"/api.*",code!~"5.."}[30d]))
/
sum(increase(http_requests_received_total{environment="production",endpoint=~"/api.*"}[30d]))

# 2. Latency
sum(increase(http_request_duration_seconds_bucket{environment="production",endpoint=~"/api.*",le="0.512"}[30d]))
/
sum(increase(http_request_duration_seconds_count{environment="production",endpoint=~"/api.*"}[30d]))

# 3. Our track - TODO: the exact endpoint label, from: count by (endpoint) (http_requests_received_total)
```

These cannot see requests that never reached the application (proxy or machine down). For that, read the
uptime percentage in the external checker.

## 4. What we do with the budget

| Budget spent | We |
|---|---|
| under 50% | Release freely |
| 50% - 100% | Small releases, one at a time, someone watching the dashboard |
| **exhausted** | **Stop feature releases.** Only reliability work until the window recovers |

Who decides when the team disagrees: TODO

## 5. Log

| Date | Budget spent | Decision |
|---|---|---|
| | | |
