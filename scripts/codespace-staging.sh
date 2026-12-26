#!/usr/bin/env bash
# =============================================================================
# codespace-staging.sh - run Session 9 "Staging" on a GitHub Codespace.
#
# WHY THIS FILE EXISTS
#   Session 9 expects a Staging machine of your own (a Mac, a Linux PC, a VM).
#   A Codespace is a throw-away Linux VM you can get in two minutes, so it works
#   as a stand-in for the DEMO. It is NOT a place to keep Staging:
#     - it stops when idle, and the runner stops with it;
#     - deleting it deletes the database volume;
#     - its Docker network drops container-to-container traffic until you run
#       `net-fix` (and again after every restart of the Codespace).
#
# HOW TO USE IT (run from the repository root, inside the Codespace terminal)
#
#   bash scripts/codespace-staging.sh doctor            1. what is wrong here?
#   bash scripts/codespace-staging.sh net-fix           2. make containers talk
#   export MSSQL_SA_PASSWORD="$(bash scripts/codespace-staging.sh password)"
#   bash scripts/codespace-staging.sh deploy-by-hand ghcr.io/<owner>/<repo>@sha256:<digest>
#                                                       3. prove it by hand first
#   (GitHub UI: Settings > Actions > Runners > New self-hosted runner > Linux x64,
#    copy the TOKEN - it is valid for one hour)
#   RUNNER_TOKEN=<token> bash scripts/codespace-staging.sh runner-install
#   bash scripts/codespace-staging.sh runner-start      4. start the runner
#   bash scripts/codespace-staging.sh runner-status
#   (GitHub UI: Settings > Environments > staging - see "GitHub side" below)
#   merge a PR to main  ->  the deploy-staging job runs HERE
#
#   When something fails:   diagnose
#   Start the database over: reset
#   When you are done:      runner-stop, then runner-remove (token needed)
#
# GitHub side (cannot be scripted here - do it in the browser)
#   Settings > Environments > New environment: staging
#     Variables : API_PORT = 8081          ASPNETCORE_ENVIRONMENT = Staging
#     Secret    : MSSQL_SA_PASSWORD  = the SAME value you exported in step 3
#     Deployment branches: main only
#   Settings > Actions > General > "Require approval for all external
#     contributors" (this runner executes code from your repository).
#
# SECRETS
#   This script never writes the password to a file and never prints it except
#   in `password`. Do not paste the password into a chat, a ticket or a commit.
#   The volume keeps the password it was CREATED with: the secret and the volume
#   must match, otherwise use `reset`.
# =============================================================================
set -euo pipefail

RUNNER_DIR="${RUNNER_DIR:-$HOME/actions-runner}"
RUNNER_LOG="${RUNNER_LOG:-$HOME/runner.log}"
RUNNER_NAME="${RUNNER_NAME:-codespace-staging}"
RUNNER_LABEL="devopslab-host"
PROJECT="devopslab-staging"
COMPOSE_FILE="${COMPOSE_FILE:-deploy/compose.yml}"

say()  { printf '\n== %s\n' "$1"; }
ok()   { printf 'OK    %s\n' "$1"; }
warn() { printf 'WARN  %s\n' "$1" >&2; }
die()  { printf 'FAIL  %s\n' "$1" >&2; exit 1; }

repo_slug() {
  # owner/repo from the git remote, or from REPO when you set it yourself.
  if [ -n "${REPO:-}" ]; then echo "$REPO"; return; fi
  git remote get-url origin 2>/dev/null | sed -E 's#^.*github\.com[:/]##; s#\.git$##'
}

need_repo_root() { [ -f "$COMPOSE_FILE" ] || die "$COMPOSE_FILE not found - run this from the repository root."; }

# -----------------------------------------------------------------------------
cmd_doctor() {
  say "Tools"
  for t in docker gh curl git; do
    if command -v "$t" >/dev/null 2>&1; then ok "$t found"; else warn "$t is missing"; fi
  done
  if docker compose version >/dev/null 2>&1; then ok "docker compose found"; else warn "docker compose is missing"; fi

  say "Machine"
  local arch; arch="$(uname -m)"
  echo "      architecture $arch"
  [ "$arch" = "x86_64" ] || warn "the runner download in this script is for x64 (x86_64) only"
  echo "      memory       $(free -m | awk '/Mem:/ {print $2" MB total, "$7" MB available"}')"

  say "Docker network (the Codespace trap)"
  if command -v iptables-legacy >/dev/null 2>&1; then
    local policy; policy="$(sudo iptables-legacy -S FORWARD 2>/dev/null | head -n 1 || true)"
    echo "      $policy"
    if [ "$policy" = "-P FORWARD DROP" ]; then
      warn "FORWARD policy is DROP: containers cannot reach each other. Run: net-fix"
    else
      ok "FORWARD policy is not DROP"
    fi
  else
    echo "      iptables-legacy is not installed: nothing to check"
  fi

  say "Runner"
  cmd_runner_status || true
}

# -----------------------------------------------------------------------------
cmd_net_fix() {
  say "Allow forwarding between containers (lost when the Codespace restarts)"
  sudo iptables-legacy -P FORWARD ACCEPT
  ok "policy set to ACCEPT"
  cmd_net_test
}

cmd_net_test() {
  say "Two containers on one fresh network must reach each other"
  docker network rm nettest >/dev/null 2>&1 || true
  docker network create nettest >/dev/null
  docker run -d --rm --network nettest --name nt-a busybox \
    sh -c 'while true; do echo hi | nc -l -p 5000; done' >/dev/null
  sleep 2
  local result=0
  docker run --rm --network nettest busybox nc -zv -w 3 nt-a 5000 || result=$?
  docker stop nt-a >/dev/null 2>&1 || true
  docker network rm nettest >/dev/null 2>&1 || true
  [ "$result" -eq 0 ] || die "containers cannot talk to each other - run net-fix, then try again"
  ok "container-to-container traffic works"
}

# -----------------------------------------------------------------------------
cmd_password() {
  # 16+ chars, upper + lower + digit, letters/digits only: meets SQL Server's
  # policy and needs no quoting anywhere. Generated fresh; never stored.
  printf 'Stg%sAa1\n' "$(openssl rand -hex 8)"
}

cmd_deploy_by_hand() {
  need_repo_root
  local image="${1:-}"
  [[ "$image" =~ ^[^@[:space:]]+@sha256:[0-9a-f]{64}$ ]] \
    || die "usage: deploy-by-hand ghcr.io/<owner>/<repo>@sha256:<64 hex>  (a digest, never a tag)"
  : "${MSSQL_SA_PASSWORD:?Set it first:  export MSSQL_SA_PASSWORD=\"\$(bash scripts/codespace-staging.sh password)\"}"
  export API_PORT="${API_PORT:-8081}"
  export ASPNETCORE_ENVIRONMENT="${ASPNETCORE_ENVIRONMENT:-Staging}"

  cmd_net_test
  say "deploy.sh"
  bash scripts/deploy.sh staging "$image"
  say "smoke-test.sh"
  bash scripts/smoke-test.sh "http://localhost:$API_PORT"
  echo
  curl -s "http://localhost:$API_PORT/"; echo
  echo "Expect:  \"environment\":\"Staging\"   and a \"version\"."
}

# -----------------------------------------------------------------------------
cmd_diagnose() {
  say "Containers of $PROJECT"
  docker ps -a --filter "label=com.docker.compose.project=$PROJECT" \
    --format 'table {{.Names}}\t{{.Status}}'
  local cid
  cid="$(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT" --filter "label=com.docker.compose.service=api" | head -n 1)"
  if [ -n "$cid" ]; then
    say "api: restarts and exit code"
    docker inspect --format 'restarts={{.RestartCount}} status={{.State.Status}} exit={{.State.ExitCode}} oom={{.State.OOMKilled}}' "$cid"
    say "api: last log lines (stack frames hidden)"
    docker logs --tail 200 "$cid" 2>&1 | grep -v -E '^\s+at ' | tail -n 15
  else
    warn "no api container - the deploy has not started it yet"
  fi
  say "Readiness from this machine"
  curl -s -o /dev/null -w 'http %{http_code}\n' --max-time 5 "http://localhost:${API_PORT:-8081}/healthz/ready" || echo "no answer"
  say "Reading the result"
  cat <<'EOF'
  error 40 in the api log, sqlserver "healthy"   -> run: net-fix  (then re-run the job)
  "Login failed for user 'sa'"                    -> the volume has another password: reset
  http 000 and the api keeps restarting           -> send the api log lines above to your instructor
EOF
}

cmd_reset() {
  need_repo_root
  say "This DELETES the Staging database volume (${PROJECT}_mssql-data)"
  read -r -p "Type yes to continue: " answer
  [ "$answer" = "yes" ] || die "cancelled"
  # `down` only needs the variables to exist; the values are not used.
  IMAGE=reset MSSQL_SA_PASSWORD="<unused>" API_PORT=1 ASPNETCORE_ENVIRONMENT=reset \
    BLUE_PORT=1 GREEN_PORT=1 DB_PASSWORD_BLUE="<unused>" DB_PASSWORD_GREEN="<unused>" \
    docker compose -p "$PROJECT" -f "$COMPOSE_FILE" down -v --remove-orphans
  ok "stack and volume removed - the next deploy creates the database with the password you export then"
}

# -----------------------------------------------------------------------------
cmd_runner_install() {
  : "${RUNNER_TOKEN:?Copy the token from Settings > Actions > Runners > New self-hosted runner (valid 1 hour), then:  RUNNER_TOKEN=... bash scripts/codespace-staging.sh runner-install}"
  [ "$(uname -m)" = "x86_64" ] || die "this script downloads the Linux x64 runner; this machine is $(uname -m)"
  local repo version url
  repo="$(repo_slug)"; [ -n "$repo" ] || die "cannot work out owner/repo - set REPO=owner/repo"
  version="$(gh api repos/actions/runner/releases/latest --jq '.tag_name' | sed 's/^v//')"
  [ -n "$version" ] || die "cannot read the latest runner version (is gh signed in?)"
  url="https://github.com/actions/runner/releases/download/v${version}/actions-runner-linux-x64-${version}.tar.gz"

  say "Download runner $version into $RUNNER_DIR"
  mkdir -p "$RUNNER_DIR"
  curl -fsSL -o "$RUNNER_DIR/runner.tar.gz" "$url"
  tar -xzf "$RUNNER_DIR/runner.tar.gz" -C "$RUNNER_DIR"
  rm -f "$RUNNER_DIR/runner.tar.gz"
  ok "unpacked"

  say "Register as '$RUNNER_NAME' with label $RUNNER_LABEL on $repo"
  ( cd "$RUNNER_DIR" && ./config.sh --unattended --replace \
      --url "https://github.com/$repo" --token "$RUNNER_TOKEN" \
      --name "$RUNNER_NAME" --labels "$RUNNER_LABEL" --work _work )
  ok "registered - next: runner-start"
}

cmd_runner_start() {
  [ -x "$RUNNER_DIR/run.sh" ] || die "runner not installed - run runner-install first"
  if pgrep -f 'Runner.Listener' >/dev/null 2>&1; then ok "runner is already running"; return; fi
  ( cd "$RUNNER_DIR" && nohup ./run.sh >"$RUNNER_LOG" 2>&1 & )
  sleep 5
  cmd_runner_status
  echo "      log: $RUNNER_LOG"
}

cmd_runner_status() {
  if pgrep -f 'Runner.Listener' >/dev/null 2>&1; then
    ok "runner process is running (GitHub should show it Idle, with label $RUNNER_LABEL)"
    tail -n 3 "$RUNNER_LOG" 2>/dev/null | sed 's/^/      /' || true
  else
    warn "runner is not running - start it with: runner-start"
    return 1
  fi
}

cmd_runner_stop() {
  if pgrep -f 'Runner.Listener' >/dev/null 2>&1; then
    pkill -f 'Runner.Listener' && ok "runner stopped"
  else
    echo "      runner was not running"
  fi
}

cmd_runner_remove() {
  : "${RUNNER_TOKEN:?A removal token is needed: Settings > Actions > Runners > the runner > Remove, copy the token, then RUNNER_TOKEN=... runner-remove}"
  cmd_runner_stop
  ( cd "$RUNNER_DIR" && ./config.sh remove --token "$RUNNER_TOKEN" )
  ok "runner removed from GitHub"
}

# -----------------------------------------------------------------------------
usage() { sed -n '2,38p' "$0" | sed 's/^# \{0,1\}//'; }

case "${1:-}" in
  doctor)         cmd_doctor ;;
  net-fix)        cmd_net_fix ;;
  net-test)       cmd_net_test ;;
  password)       cmd_password ;;
  deploy-by-hand) shift; cmd_deploy_by_hand "$@" ;;
  diagnose)       cmd_diagnose ;;
  reset)          cmd_reset ;;
  runner-install) cmd_runner_install ;;
  runner-start)   cmd_runner_start ;;
  runner-status)  cmd_runner_status ;;
  runner-stop)    cmd_runner_stop ;;
  runner-remove)  cmd_runner_remove ;;
  *)              usage; exit 2 ;;
esac
