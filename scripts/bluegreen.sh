#!/usr/bin/env bash
# Blue-Green building blocks for one environment on this machine (Session 11).
#
# Two ways to use it:
#
#   1. By hand, one move at a time - to SEE what a release is made of:
#
#        bash scripts/bluegreen.sh status staging
#        bash scripts/bluegreen.sh start  staging green ghcr.io/<owner>/<repo>@sha256:<digest>
#        bash scripts/bluegreen.sh switch staging green      # move ALL traffic; reload, not restart
#        bash scripts/bluegreen.sh stop   staging blue
#
#   2. As a library: scripts/deploy.sh sources this file and calls the same
#      functions, in the one order that is safe.
#
# Needs, from the environment (GitHub Environment in the pipeline, `export` by hand):
#   MSSQL_SA_PASSWORD   API_PORT   ASPNETCORE_ENVIRONMENT
#
# Ports:  proxy = API_PORT (public)   blue = API_PORT+100   green = API_PORT+200
#         The colour ports are bound to 127.0.0.1: they exist so that a colour
#         can be checked BEFORE any user is sent to it.

# Git Bash on Windows rewrites arguments that look like Unix paths. Switch that off.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

# The image we promote is the amd64 image CI built and verified. On an Apple
# silicon Mac this makes Docker pull and run exactly that, under Rosetta,
# instead of choosing by host architecture. A no-op on an x64 host.
export DOCKER_DEFAULT_PLATFORM="${DOCKER_DEFAULT_PLATFORM:-linux/amd64}"

BG_PLACEHOLDER="devopslab/not-deployed"

bg_say()  { printf '\n== %s\n' "$1"; }
bg_ok()   { printf 'OK    %s\n' "$1"; }
bg_fail() { printf 'FAIL  %s\n' "$1" >&2; return 1; }

bg_other() { if [ "$1" = "blue" ]; then echo green; else echo blue; fi; }

bg_is_colour() { [ "$1" = "blue" ] || [ "$1" = "green" ]; }

bg_is_digest_ref() { [[ "$1" =~ ^[^@[:space:]]+@sha256:[0-9a-f]{64}$ ]]; }

# Container id of a service in this environment ("" if none). $2=all also
# returns a stopped container.
bg_cid() {
  local all=""
  [ "${2:-}" = "all" ] && all="-a"
  # shellcheck disable=SC2086  # $all is empty or exactly "-a"
  docker ps -q $all \
    --filter "label=com.docker.compose.project=$PROJECT" \
    --filter "label=com.docker.compose.service=$1" \
    --filter "label=com.docker.compose.oneoff=False" | head -n 1
}

# The image reference a colour was started with ("" if it never was).
bg_image() {
  local cid
  cid="$(bg_cid "api-$1" all)"
  [ -n "$cid" ] || return 0
  docker inspect --format '{{.Config.Image}}' "$cid"
}

bg_port() { if [ "$1" = "blue" ]; then echo "$BLUE_PORT"; else echo "$GREEN_PORT"; fi; }

bg_url() { echo "http://localhost:$(bg_port "$1")"; }

bg_compose() { docker compose -p "$PROJECT" -f "$COMPOSE_FILE" "$@"; }

# HTTP status of one GET ("000" when nothing answers).
bg_http() {
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time "${2:-5}" "$1" 2>/dev/null || true)"
  [ -n "$code" ] || code="000"
  echo "$code"
}

# Which colour the proxy sends traffic to ("" when there is no proxy yet).
# The proxy's own configuration is the single source of truth.
bg_active() {
  local cid
  cid="$(bg_cid proxy)"
  [ -n "$cid" ] || return 0
  docker exec "$cid" cat /etc/nginx/conf.d/default.conf 2>/dev/null \
    | grep -oE 'X-Colour (blue|green)' | head -n 1 | cut -d' ' -f2 || true
}

# Sets everything the Compose file and the other functions need.
bg_init() {
  ENVIRONMENT="${1:-}"
  case "$ENVIRONMENT" in
    staging|production) ;;
    *) printf "FAIL  environment must be staging or production, got '%s'\n" "$ENVIRONMENT" >&2; return 2 ;;
  esac
  : "${MSSQL_SA_PASSWORD:?MSSQL_SA_PASSWORD is not set (environment secret)}"
  : "${API_PORT:?API_PORT is not set (environment variable)}"
  : "${ASPNETCORE_ENVIRONMENT:?ASPNETCORE_ENVIRONMENT is not set (environment variable)}"

  COMPOSE_FILE="${COMPOSE_FILE:-deploy/compose.yml}"
  NGINX_TEMPLATE="${NGINX_TEMPLATE:-deploy/nginx/app.conf.template}"
  [ -f "$COMPOSE_FILE" ]   || { bg_fail "$COMPOSE_FILE not found - run from the repository root."; return 1; }
  [ -f "$NGINX_TEMPLATE" ] || { bg_fail "$NGINX_TEMPLATE not found - run from the repository root."; return 1; }

  PROJECT="devopslab-$ENVIRONMENT"
  BASE_URL="http://localhost:$API_PORT"
  export BLUE_PORT=$((API_PORT + 100))
  export GREEN_PORT=$((API_PORT + 200))

  # Each colour keeps the image it is running; a colour that never ran gets a
  # placeholder that is never started.
  IMAGE_BLUE="$(bg_image blue)";   export IMAGE_BLUE="${IMAGE_BLUE:-$BG_PLACEHOLDER}"
  IMAGE_GREEN="$(bg_image green)"; export IMAGE_GREEN="${IMAGE_GREEN:-$BG_PLACEHOLDER}"

  # Normal operation: both colours use the real password, no fault injection.
  export DB_PASSWORD_BLUE="$MSSQL_SA_PASSWORD"  DB_PASSWORD_GREEN="$MSSQL_SA_PASSWORD"
  export CHAOS_PERCENT_BLUE=0 CHAOS_PERCENT_GREEN=0 CHAOS_AFTER_BLUE=0 CHAOS_AFTER_GREEN=0
}

# Start ONE colour with an image - always as a FRESH container, even when the
# image is the one it already had: a release starts from a clean process.
# The other colour and the proxy are not touched.
bg_start() {
  local colour="$1" ref="$2"
  if [ "$colour" = "blue" ]; then export IMAGE_BLUE="$ref"; else export IMAGE_GREEN="$ref"; fi
  bg_compose up -d --no-deps --force-recreate "api-$colour"
}

# Poll a colour's own port until /healthz/ready answers 200. Never a fixed sleep.
bg_wait_ready() {
  local colour="$1" timeout="${2:-180}" url deadline cid restarts
  url="$(bg_url "$colour")/healthz/ready"
  cid="$(bg_compose ps -q "api-$colour" 2>/dev/null | head -n 1)"
  deadline=$(( $(date +%s) + timeout ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    [ "$(bg_http "$url")" = "200" ] && return 0
    # Fail fast: a colour that keeps crashing will not become ready by waiting.
    if [ -n "$cid" ]; then
      restarts="$(docker inspect --format '{{.RestartCount}}' "$cid" 2>/dev/null || echo 0)"
      if [ "$restarts" -ge 3 ]; then
        echo "FAIL  api-$colour keeps crashing (restarts=$restarts) - waiting longer will not help" >&2
        bg_compose logs --tail 40 "api-$colour" >&2 || true
        return 1
      fi
    fi
    sleep 2
  done
  return 1
}

bg_stop() { bg_compose stop "api-$1" >/dev/null; }

# Move ALL traffic to one colour.
#   proxy running      -> write the new configuration, `nginx -t`, `nginx -s reload`
#   no proxy yet       -> first Blue-Green release of this environment: write
#                         the configuration into the proxy's volume, remove the
#                         single `api` container of Sessions 9-10 (it holds the
#                         public port), start the proxy
# Refuses a colour that is not ready, unless BG_FORCE=1 (the "wrong order" drill).
bg_switch() {
  local colour="$1" cid legacy
  bg_is_colour "$colour" || { echo "FAIL  colour must be blue or green" >&2; return 2; }

  if [ "${BG_FORCE:-0}" != "1" ] && [ "$(bg_http "$(bg_url "$colour")/healthz/ready")" != "200" ]; then
    bg_fail "$colour is not ready - traffic is NOT moved. (Users are never the test.)"
    return 1
  fi

  cid="$(bg_cid proxy)"
  if [ -n "$cid" ]; then
    # shellcheck disable=SC2016  # runs inside the proxy container
    sed "s/__ACTIVE__/$colour/g" "$NGINX_TEMPLATE" | docker exec -i "$cid" sh -c '
      set -e
      cd /etc/nginx/conf.d
      [ -f default.conf ] && cp default.conf default.conf.prev
      cat > default.conf
      if nginx -t 2>/tmp/nginx-test.log; then
        nginx -s reload
      else
        cat /tmp/nginx-test.log >&2
        [ -f default.conf.prev ] && cp default.conf.prev default.conf
        exit 1
      fi' || { bg_fail "Nginx rejected the configuration - the old one is still active."; return 1; }
  else
    echo "      first Blue-Green release here: starting the proxy on port $API_PORT"
    sed "s/__ACTIVE__/$colour/g" "$NGINX_TEMPLATE" \
      | bg_compose run --rm -T --no-deps --entrypoint sh proxy -c 'cat > /etc/nginx/conf.d/default.conf' \
      || { bg_fail "cannot write the proxy configuration"; return 1; }
    legacy="$(bg_cid api all)"
    if [ -n "$legacy" ]; then
      echo "      removing the single 'api' container of Sessions 9-10 (a few seconds without service - once)"
      docker rm -f "$legacy" >/dev/null
    fi
    bg_compose up -d --no-deps proxy || { bg_fail "cannot start the proxy"; return 1; }
  fi

  # Believe the response, not the command: wait until the proxy answers as $colour.
  local deadline
  deadline=$(( $(date +%s) + 20 ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    if curl -s -o /dev/null -D - --max-time 3 "$BASE_URL/healthz/live" 2>/dev/null \
         | tr -d '\r' | grep -qi "^x-colour: $colour\$"; then
      return 0
    fi
    sleep 1
  done
  bg_fail "the proxy does not answer as $colour"
  return 1
}

bg_status() {
  local active colour img cid state ready
  active="$(bg_active)"
  printf 'Environment  %s   (public: %s)\n' "$ENVIRONMENT" "$BASE_URL"
  printf 'Active       %s\n\n' "${active:-none - no proxy yet}"
  printf '%-7s %-9s %-9s %-7s %s\n' COLOUR ROLE STATE READY IMAGE
  for colour in blue green; do
    img="$(bg_image "$colour")"
    cid="$(bg_cid "api-$colour")"
    if [ -n "$cid" ]; then state="running"; else state="stopped"; fi
    [ -n "$img" ] || state="-"
    if [ "$state" = "running" ]; then ready="$(bg_http "$(bg_url "$colour")/healthz/ready")"; else ready="-"; fi
    if [ "$colour" = "$active" ]; then role="ACTIVE"; elif [ -n "$img" ]; then role="standby"; else role="-"; fi
    printf '%-7s %-9s %-9s %-7s %s\n' "$colour" "$role" "$state" "$ready" "${img:--}"
  done
}

# ---------------------------------------------------------------- CLI ------
# Only when executed, not when sourced by deploy.sh.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -euo pipefail
  usage() {
    cat >&2 <<'USAGE'
usage: bluegreen.sh status <staging|production>
       bluegreen.sh active <staging|production>
       bluegreen.sh start  <staging|production> <blue|green> <image@sha256:digest>
       bluegreen.sh switch <staging|production> <blue|green>
       bluegreen.sh stop   <staging|production> <blue|green>
USAGE
    exit 2
  }
  cmd="${1:-}"; env_name="${2:-}"
  [ -n "$cmd" ] && [ -n "$env_name" ] || usage
  bg_init "$env_name"

  case "$cmd" in
    status) bg_status ;;
    active) bg_active ;;
    start)
      colour="${3:-}"; ref="${4:-}"
      bg_is_colour "$colour" || usage
      bg_is_digest_ref "$ref" || { bg_fail "'$ref' is not image@sha256:<64 hex>. Deploy by digest, never by tag."; exit 1; }
      [ "$colour" != "$(bg_active)" ] || { bg_fail "$colour is serving the users right now. Start the OTHER colour, then switch."; exit 1; }
      docker pull "$ref" >/dev/null || { bg_fail "cannot pull $ref"; exit 1; }
      bg_start "$colour" "$ref"
      if bg_wait_ready "$colour" "${READY_TIMEOUT:-180}"; then
        bg_ok "$colour is ready on $(bg_url "$colour") - no user traffic yet"
      else
        bg_fail "$colour did not become ready"; exit 1
      fi
      ;;
    switch)
      colour="${3:-}"; bg_is_colour "$colour" || usage
      bg_switch "$colour"
      bg_ok "all traffic on $BASE_URL now goes to $colour"
      ;;
    stop)
      colour="${3:-}"; bg_is_colour "$colour" || usage
      [ "$colour" != "$(bg_active)" ] || { bg_fail "$colour is serving the users right now. Switch first."; exit 1; }
      bg_stop "$colour"
      bg_ok "$colour stopped"
      ;;
    *) usage ;;
  esac
fi
