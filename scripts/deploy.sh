#!/usr/bin/env bash
# Deploy ONE image, by digest, to ONE environment on this machine.
#
#   bash scripts/deploy.sh staging ghcr.io/<owner>/<repo>@sha256:<digest>
#
# Reads from the environment (the deploy job gets them from the GitHub
# Environment - never from a file in the repository):
#   MSSQL_SA_PASSWORD        secret
#   API_PORT                 variable   8081 staging, 8082 production
#   ASPNETCORE_ENVIRONMENT   variable   Staging | Production
#
# Order (Session 10) - it is a requirement, not a convention:
#
#   pull -> database up -> BACKUP -> MIGRATE -> start the new version
#        -> wait for readiness -> verify the running digest
#
#   - Backup BEFORE migrate: the last way back if the migration is wrong.
#   - Migrate BEFORE the new version starts: the new code never meets an old
#     schema. The OLD version keeps serving on the NEW schema meanwhile -
#     which is why every migration must be backward compatible (Expand).
#   - The migration bundle (/app/efbundle) is INSIDE the image: the migration
#     that ran in Staging is, byte for byte, the one that runs in Production.
#
# Exit code 0 only when the requested digest is running AND ready.
# Anything else is non-zero, and the pipeline stops.
set -euo pipefail

# Git Bash on Windows rewrites arguments that look like Unix paths
# ("/app/x" becomes "C:/Program Files/Git/app/x"). Switch that off.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

# The image we promote is the amd64 image CI built and verified. On an Apple
# silicon Mac this makes Docker pull and run exactly that, under Rosetta,
# instead of choosing by host architecture. A no-op on an x64 host.
export DOCKER_DEFAULT_PLATFORM="${DOCKER_DEFAULT_PLATFORM:-linux/amd64}"

ENVIRONMENT="${1:-}"
IMAGE_REF="${2:-}"
READY_TIMEOUT="${READY_TIMEOUT:-180}"
COMPOSE_FILE="${COMPOSE_FILE:-deploy/compose.yml}"
DATABASE="${DATABASE:-DevOpsLab}"
KEEP_BACKUPS="${KEEP_BACKUPS:-5}"

say()  { printf '\n== %s\n' "$1"; }
ok()   { printf 'OK    %s\n' "$1"; }
die()  { printf 'FAIL  %s\n' "$1" >&2; exit 1; }

# --- 0. Refuse anything that is not exactly what we promote -----------------
case "$ENVIRONMENT" in
  staging|production) ;;
  *) echo "usage: deploy.sh <staging|production> <image@sha256:digest>" >&2; exit 2 ;;
esac

if ! [[ "$IMAGE_REF" =~ ^[^@[:space:]]+@sha256:[0-9a-f]{64}$ ]]; then
  die "'$IMAGE_REF' is not image@sha256:<64 hex>. Deploy by digest, never by tag."
fi

: "${MSSQL_SA_PASSWORD:?MSSQL_SA_PASSWORD is not set (environment secret)}"
: "${API_PORT:?API_PORT is not set (environment variable)}"
: "${ASPNETCORE_ENVIRONMENT:?ASPNETCORE_ENVIRONMENT is not set (environment variable)}"
[ -f "$COMPOSE_FILE" ] || die "$COMPOSE_FILE not found - run from the repository root."

PROJECT="devopslab-$ENVIRONMENT"
BASE_URL="http://localhost:$API_PORT"
export IMAGE="$IMAGE_REF"

compose() { docker compose -p "$PROJECT" -f "$COMPOSE_FILE" "$@"; }

say "Deploying to $ENVIRONMENT"
echo "      image    $IMAGE_REF"
echo "      project  $PROJECT"
echo "      url      $BASE_URL"

# --- 1. Pull exactly these bytes --------------------------------------------
say "1. Pull by digest"
docker pull "$IMAGE_REF" >/dev/null || die "cannot pull $IMAGE_REF - is the package public?"
ok "pulled"

# --- 2. The database must be up before anything touches it -------------------
say "2. Database up"
compose up -d --wait sqlserver || die "the database did not become healthy"
ok "sqlserver healthy"

# Runs one query inside the database container. The password never leaves it.
sql() {
  # shellcheck disable=SC2016  # expanded by the shell INSIDE the container
  compose exec -T sqlserver bash -c \
    '/opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -h -1 -W -Q "$0"' "$1"
}

# --- 3. BACKUP - before the schema changes -----------------------------------
say "3. Backup"
exists="$(sql "SET NOCOUNT ON; SELECT CASE WHEN DB_ID('$DATABASE') IS NULL THEN 0 ELSE 1 END" | tr -d '[:space:]')" \
  || die "cannot query the database server"
if [ "$exists" = "1" ]; then
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  short="${IMAGE_REF#*@sha256:}"; short="${short:0:12}"
  backup="/var/opt/mssql/backup/$DATABASE-$ENVIRONMENT-$stamp-before-$short.bak"
  compose exec -T sqlserver mkdir -p /var/opt/mssql/backup || die "cannot create the backup folder"
  sql "BACKUP DATABASE [$DATABASE] TO DISK = N'$backup' WITH INIT, FORMAT, CHECKSUM" >/dev/null \
    || die "BACKUP failed - nothing has been changed, stopping here"
  # A backup nobody has read back is a hope, not a backup.
  sql "RESTORE VERIFYONLY FROM DISK = N'$backup' WITH CHECKSUM" >/dev/null \
    || die "the backup file cannot be read back - stopping before the migration"
  ok "backup verified: $backup"
  # Keep the newest $KEEP_BACKUPS for this environment.
  # shellcheck disable=SC2016  # expanded by the shell INSIDE the container
  compose exec -T sqlserver bash -c \
    'ls -1t /var/opt/mssql/backup/*-"$0"-*.bak 2>/dev/null | tail -n +"$1" | xargs -r rm -f --' \
    "$ENVIRONMENT" "$((KEEP_BACKUPS + 1))" || true
else
  backup="(none - first deployment, the database does not exist yet)"
  ok "no database yet - nothing to back up"
fi

# --- 4. MIGRATE - with the bundle that is inside the image -------------------
say "4. Migrate"
if [ "${MIGRATE_ON_STARTUP:-false}" = "true" ]; then
  # Class-wide fallback only (instructor-solution/README.md). Loses "the new
  # version never meets an old schema"; keeps the backup above.
  echo "WARN  MIGRATE_ON_STARTUP=true - the bundle is skipped; the application migrates itself when it starts."
elif ! compose run --rm -T --no-deps --entrypoint /app/efbundle api; then
  echo "      The schema may be partly changed. The backup taken above is:" >&2
  echo "      $backup" >&2
  die "the migration failed - the new version was NOT started"
else
  ok "schema is up to date"
fi

# --- 5. Start (or replace) the application ------------------------------------
say "5. Start $PROJECT"
compose up -d --remove-orphans || die "docker compose up failed"
ok "containers started"

# --- 6. Wait for READINESS - poll, never sleep a fixed time ------------------
say "6. Wait for $BASE_URL/healthz/ready (up to ${READY_TIMEOUT}s)"
cid="$(compose ps -q api | head -n 1)"
[ -n "$cid" ] || die "no api container in project $PROJECT"
deadline=$(( $(date +%s) + READY_TIMEOUT ))
ready=0
while [ "$(date +%s)" -lt "$deadline" ]; do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$BASE_URL/healthz/ready" 2>/dev/null || true)"
  if [ "$code" = "200" ]; then ready=1; break; fi
  # Fail fast: an api that keeps crashing will not become ready by waiting.
  # (restart: unless-stopped brings it back, so look at the restart count.)
  restarts="$(docker inspect --format '{{.RestartCount}}' "$cid" 2>/dev/null || echo 0)"
  status="$(docker inspect --format '{{.State.Status}}' "$cid" 2>/dev/null || echo unknown)"
  if [ "$restarts" -ge 3 ] || [ "$status" = "dead" ]; then
    echo "---- the api container is crash-looping (restarts=$restarts, status=$status) ----" >&2
    compose logs --tail 40 api >&2 || true
    die "$ENVIRONMENT api keeps crashing - waiting longer will not help"
  fi
  sleep 3
done
if [ "$ready" -ne 1 ]; then
  echo "---- last 40 log lines of the api container ----" >&2
  compose logs --tail 40 api >&2 || true
  die "$ENVIRONMENT did not become ready within ${READY_TIMEOUT}s"
fi
ok "ready"

# --- 7. Prove the thing that is running is the thing we asked for ------------
say "7. Verify the running image"
running="$(docker inspect --format '{{.Config.Image}}' "$cid")"
[ "$running" = "$IMAGE_REF" ] || die "running '$running', expected '$IMAGE_REF'"
ok "running $running"

say "DEPLOYED  $ENVIRONMENT  ${IMAGE_REF#*@}"
echo "      backup   $backup"
