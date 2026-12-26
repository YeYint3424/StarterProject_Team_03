# RUNBOOK - DevOpsLab (Team 03, Lifecycle)

> **DRAFT, not tested yet.** Fill every `TODO`, then let somebody who did not write it use it in the cross drill.

**Who this is for:** a teammate who did not build this, at 3 a.m., alone.
**Last drill:** TODO date · recovered in TODO mm:ss by TODO name

## 1. People

| Role | Who | How to reach them at night |
|---|---|---|
| On call this week | TODO | TODO |
| Backup | TODO | TODO |
| Knows the database | TODO | TODO |
| Instructor (last resort) | TODO | TODO |

**Passwords are not in this file.** They are in: TODO (and who can open it).

## 2. System map

```
user -> proxy :8081 -> api-blue  (127.0.0.1:8181) -+
                   \-> api-green (127.0.0.1:8281) -+-> sqlserver (ONE database)
        only one colour receives traffic
```

| Thing | Name | Where |
|---|---|---|
| Staging / Production door | `proxy` | `http://localhost:8081` / `:8082` |
| Containers (Staging) | `devopslab-staging-proxy-1`, `-api-blue-1`, `-api-green-1`, `-sqlserver-1` | `docker ps -a --filter name=devopslab-staging` |
| Dashboard | Grafana, *Golden Signals* | http://localhost:3000 |
| Alert channel | TODO | TODO |
| External checker | Uptime Kuma, runs on the machine of: TODO | http://localhost:3001 on that machine |

The host is a GitHub Codespace. After it restarts, run `bash scripts/codespace-staging.sh net-fix` first.

## 3. The first three minutes

```bash
cd /workspaces/StarterProject_Team_03
read -rsp "Staging password: " MSSQL_SA_PASSWORD; echo; export MSSQL_SA_PASSWORD API_PORT=8081 ASPNETCORE_ENVIRONMENT=Staging
```

1. Write in the channel: *"Looking at it - <name>, <time>."*
2. `curl -s -o /dev/null -w '%{http_code}\n' http://localhost:8081/healthz/ready`

   | Answer | It means | Go to |
   |---|---|---|
   | `200` | Proxy, active colour and database answer. The fault is in the code or in the speed | 5.2 or 5.3 |
   | `503` | The active colour runs but cannot use the database | 5.4, row `503` |
   | `502` / `504` | The proxy runs; the active colour does not answer | 5.4, row `502` |
   | `000` | Nothing listens on the public port | 5.4, row `000` |

3. `bash scripts/bluegreen.sh status staging`

   | You see | It means | Go to |
   |---|---|---|
   | ACTIVE bad, standby READY `200` | That version or its settings are bad | 4.2, roll back |
   | Both bad | Something they share: the database, or both were killed | 5.1 |

## 4. How to ...

### 4.1 Read the logs, and follow one request by its correlation ID

1. `bash scripts/logs.sh staging --status 5xx --since 15m` → a table of failed requests. Copy one id.
2. `bash scripts/logs.sh staging --id <the id>` → the exception and the request summary, with the same id.

Nothing printed? There was no failed request in that time, or the app never received it → 5.4.

### 4.2 Roll back

Command: `bash scripts/bluegreen.sh switch staging <the standby colour>`
You must see: `OK    all traffic on http://localhost:8081 now goes to <colour>`
Roll back does **not** help when: both colours are bad. They use the same database → 5.1.
It refuses with `is not ready - traffic is NOT moved`? The standby is bad too → 5.1.

### 4.3 Look into a container that has no shell

| Do | You must see |
|---|---|
| `docker logs --tail 50 devopslab-staging-api-blue-1` | The last log lines |
| `docker inspect -f '{{.State.Status}} exit={{.State.ExitCode}} restarts={{.RestartCount}}' devopslab-staging-api-blue-1` | `running exit=0 restarts=0` |
| `docker run --rm --network container:devopslab-staging-api-blue-1 curlimages/curl -s -m 5 http://localhost:8080/healthz/ready` | `Healthy` in the answer |

### 4.4 Silence an alert (planned work only)

`bash scripts/observability.sh silence staging 1h "<reason>"` - always with an end and a reason.

## 5. One section per alert

### 5.1 ServiceDown

**It means:** Prometheus cannot reach blue or green. Users get an error on every page.

| # | Do | You must see | If not |
|---|---|---|---|
| 1 | `docker ps -a --filter name=devopslab-staging --format '{{.Names}} {{.Status}}'` | Four lines, all `Up` | Note which say `Exited`, go on |
| 2 | `docker start devopslab-staging-sqlserver-1`, wait 30 s, repeat step 1 | sqlserver `Up ... (healthy)` | `docker logs --tail 50 devopslab-staging-sqlserver-1`, call who knows the database |
| 3 | `docker start devopslab-staging-api-blue-1 devopslab-staging-api-green-1` | Both names printed | 4.3 |
| 4 | `bash scripts/bluegreen.sh status staging` | At least one colour READY `200` (wait up to 1 min) | 4.3 |
| 5 | `bash scripts/bluegreen.sh switch staging <the READY colour>` - also when it is already active: Nginx must look up its new address | `OK    all traffic ...` | Step 1: is the proxy `Up`? |
| 6 | `curl -s -o /dev/null -w '%{http_code}\n' http://localhost:8081/api/products` | `200` - **write it in the channel, with the time** | 5.4 |

### 5.2 HighErrorRate

**It means:** more than 5% of `/api` requests have been answered 5xx for a minute.

| # | Do | You must see | If not |
|---|---|---|---|
| 1 | `bash scripts/bluegreen.sh status staging` | One line `ACTIVE`, one line `standby`; the standby is `running` with READY `200` | Standby not ready → step 4 |
| 2 | `bash scripts/bluegreen.sh switch staging <the standby colour>` | `OK    all traffic on http://localhost:8081 now goes to <colour>` | `is not ready` → step 4 |
| 3 | `for i in 1 2 3 4 5; do curl -s -o /dev/null -w '%{http_code} ' http://localhost:8081/api/products; done` | `200 200 200 200 200` - **users are served again. Write it in the channel, with the time.** | Still 5xx → step 4 |
| 4 | `curl -s -o /dev/null -w '%{http_code}\n' http://localhost:8081/healthz/ready` | `200` → the fault is in the code of both versions: 4.1, find one failing request | `503` → the database: 5.4 |

Only now look for the cause (4.1). Mitigate first.

### 5.3 HighLatencyP95

**It means:** 1 request in 20 has taken longer than half a second for two minutes. Users are still served.

| # | Do | You must see | If not |
|---|---|---|---|
| 1 | Did an outage end in the last 5 minutes? | No | Yes → wait 5 minutes, it resolves by itself |
| 2 | `docker stats --no-stream` | No container near 100% of its CPU or memory | A load test (`k6`) is running → stop it |
| 3 | `free -m` | `available` above 500 | Too little memory → stop the Development stack: `docker compose down` |
| 4 | Dashboard: did it start with a release? | No → 4.1, look for slow endpoints | Yes → 4.2, roll back |

### 5.4 External check says DOWN

`curl -s -o /dev/null -w '%{http_code}\n' http://localhost:8081/healthz/ready`

| Answer | Do | You must see |
|---|---|---|
| `000` | `docker start devopslab-staging-proxy-1` | `200` from the command above. The proxy exits again? Its colour is not running → 5.1 step 3, then this row again |
| `502` / `504` | 5.1, from step 3 | `OK    all traffic ...` |
| `503` | `docker ps -a --filter name=devopslab-staging-sqlserver` → `Exited`? `docker start devopslab-staging-sqlserver-1` and wait 30 s | `Up ... (healthy)`, then `200` |
| `503`, database is healthy | One colour has a wrong connection string. `bluegreen.sh status staging`: standby READY `200`? → 4.2 | `OK    all traffic ...` |
| `200` | The service is fine from here: the network, or the checker's machine | Ask the owner of the checker |

## 6. When it is over

- [ ] The RESOLVED / UP message arrived in the channel
- [ ] Times written down: broken · alert · someone looked · recovered
- [ ] What this file did not say is now in this file
- [ ] A postmortem is planned (Session 14)
