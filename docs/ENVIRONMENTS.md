# Environments

One image, promoted by digest. Everything that differs between environments
comes from the environment, **never from the image**.

| Setting | Development (Compose) | Staging (Session 9) | Production (Session 10) | Source |
|---|---|---|---|---|
| `ASPNETCORE_ENVIRONMENT` | `Development` | `Staging` | `Production` | environment variable |
| `ConnectionStrings__Default` | built by `docker-compose.yml` from `.env` | built by `deploy/compose.yml` from the Environment secret `MSSQL_SA_PASSWORD` | the same, with Production's own secret | secret |
| Database password (`MSSQL_SA_PASSWORD`) | `.env` (git-ignored) | GitHub Environment `staging` — secret | GitHub Environment `production` — secret | secret |
| `ASPNETCORE_HTTP_PORTS` | `8080` | `8080` | `8080` | environment variable (image default) |
| Published port | `8080` (`API_PORT`) | `8081` | `8082` | environment variable |
| Image | built locally (`devopslab-api:local`) | `ghcr.io/yeyint3424/starterproject_team_03@sha256:<digest>` | **the same digest** that passed Staging | registry |

## What the search found, and what we decided

Search used: `grep -rn -i -E 'localhost|staging|production|prod|\.internal|:1433' src/ --include=*.cs --include=*.json`
(hits for the word *Product* are noise and are not listed).

| Hit | Decision |
|---|---|
| `src/DevOpsLab.WebApi/appsettings.json` — `Server=localhost,1433;…` (no password) | A **default for local development**. Every other environment overrides it with `ConnectionStrings__Default`. The password is never in the file. |
| `src/DevOpsLab.WebApi/Properties/launchSettings.json` — `http://localhost:5080` | Used only by `dotnet run` on a developer machine. Not part of the image. |
| `src/DevOpsLab.WebApi/Program.cs` — migrates at startup only when `IsDevelopment()` | Since Session 10 the pipeline applies migrations in Staging and Production, with the bundle inside the image. |
| `src/DevOpsLab.WebApi/Program.cs` — `app.Environment.EnvironmentName` returned by `GET /` | Reads the environment name; does not branch on it. Good: it lets a smoke test confirm *where* it is talking to. |

## How a change reaches Staging

1. A pull request is merged to `main`.
2. `build-and-test`, `sast`, `supply-chain` run; any red one ends it here.
3. `publish` pushes the scanned image and outputs its **digest**.
4. `deploy-staging` (self-hosted runner with the label `devopslab-host`, GitHub Environment `staging`):
   verify provenance -> `scripts/deploy.sh staging <image>@<digest>` -> `scripts/smoke-test.sh`.
5. Smoke test red -> the job fails -> nothing is promoted any further.

What belongs to Staging, and where it comes from:

| What | Where it lives |
|---|---|
| Compose project | `devopslab-staging` (its own network and its own volume `mssql-data`) |
| Port | `API_PORT` = `8081`, an Environment **variable** |
| Environment name | `ASPNETCORE_ENVIRONMENT` = `Staging`, an Environment **variable** |
| Database password | `MSSQL_SA_PASSWORD`, an Environment **secret** (never the Development one) |
| Deployed image | `ghcr.io/yeyint3424/starterproject_team_03@sha256:<digest>` - always a digest, never a tag |

To see what is running on the Staging host: `docker ps`, or the summary of the latest
*deploy-staging* run (it records image, digest and commit).

Staging host: a GitHub Codespace (Linux x64), runner `codespace-staging`, label `devopslab-host`.
Run `bash scripts/codespace-staging.sh net-fix` and `runner-start` after every Codespace restart.

## Blue-Green (Session 11)

Each environment runs two copies of the API on **one** database. The proxy sends all traffic to one of them.

| Door | Staging | Production | Who can use it |
|---|---|---|---|
| `proxy` (public) | 8081 | 8082 | everybody |
| `api-blue` | 8181 | 8182 | this machine only |
| `api-green` | 8281 | 8282 | this machine only |

See which colour is active: `bash scripts/bluegreen.sh status staging`

## Production

Session 10: the same digest, after Staging is green and a reviewer approves. Not deployed yet.
