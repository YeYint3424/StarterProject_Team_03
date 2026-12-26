#!/usr/bin/env bash
# Release ONE image, by digest, to ONE environment - Blue-Green, with
# automated rollback (Session 11).
#
#   bash scripts/deploy.sh staging ghcr.io/<owner>/<repo>@sha256:<digest>
#
# Reads from the environment: MSSQL_SA_PASSWORD, API_PORT, ASPNETCORE_ENVIRONMENT.
#
# The order is the lesson. Each step exists because of something that went
# wrong in an earlier session:
#
#    1  pull by digest                               (S8  - never a tag)
#    2  database up
#    3  BACKUP, and read it back                     (S10 - the last way back)
#    4  MIGRATE with the bundle inside the image     (S10 - before new code runs)
#    5  the version STILL SERVING passes the smoke   (S10 - Expand: the old
#       test on the new schema                              version must survive)
#    6  start the new version as the IDLE colour     - users still on the old one
#    7  wait for /healthz/ready on the idle colour   (S6  - poll, never sleep)
#    8  smoke test the idle colour                   (S4  - users are never the test)
#    9  SWITCH: nginx -t, nginx -s reload            - no connection is dropped
#   10  watch real traffic through the proxy
#   11  keep the previous colour running            - it is the way back
#
# AUTOMATED ROLLBACK - nobody is asked:
#   step 7 times out   -> traffic never moved; the new colour is stopped
#   step 8 is red      -> traffic never moved; the new colour is stopped
#   step 10 sees 5xx   -> traffic is switched BACK to the previous colour
# In all three cases the exit code is non-zero: a failed release is a red pipeline.
#
# Release drills (STAGING ONLY, by hand, never in the pipeline):
#   INJECT=ready   the new colour gets a wrong database password   -> step 7
#   INJECT=smoke   the new colour fails every /api request         -> step 8
#   INJECT=late    the new colour starts failing after CHAOS_AFTER -> step 10
#   UNSAFE_SWITCH_BEFORE_READY=1   switch first, check later - the WRONG order
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/bluegreen.sh
. "$HERE/bluegreen.sh"

ENVIRONMENT="${1:-}"
IMAGE_REF="${2:-}"
READY_TIMEOUT="${READY_TIMEOUT:-180}"
VERIFY_SECONDS="${VERIFY_SECONDS:-30}"      # step 10: how long to watch
MAX_ERRORS="${MAX_ERRORS:-2}"               # step 10: this many 5xx -> roll back at once
DATABASE="${DATABASE:-DevOpsLab}"
KEEP_BACKUPS="${KEEP_BACKUPS:-5}"
SMOKE="${SMOKE:-$HERE/smoke-test.sh}"
INJECT="${INJECT:-none}"
CHAOS_AFTER="${CHAOS_AFTER:-45}"

say() { bg_say "$1"; }
ok()  { bg_ok "$1"; }
die() { printf 'FAIL  %s\n' "$1" >&2; exit 1; }

# --- 0. Refuse anything that is not exactly what we promote -----------------
case "$ENVIRONMENT" in
  staging|production) ;;
  *) echo "usage: deploy.sh <staging|production> <image@sha256:digest>" >&2; exit 2 ;;
esac
bg_is_digest_ref "$IMAGE_REF" \
  || die "'$IMAGE_REF' is not image@sha256:<64 hex>. Deploy by digest, never by tag."
[ -f "$SMOKE" ] || die "$SMOKE not found."
case "$INJECT" in
  none) ;;
  ready|smoke|late)
    [ "$ENVIRONMENT" = "staging" ] || die "INJECT is a release drill: staging only."
    [ -z "${GITHUB_ACTIONS:-}" ]   || die "INJECT is a release drill: by hand only, never in the pipeline." ;;
  *) die "INJECT must be none, ready, smoke or late." ;;
esac
if [ "${UNSAFE_SWITCH_BEFORE_READY:-0}" = "1" ]; then
  [ "$ENVIRONMENT" = "staging" ] && [ -z "${GITHUB_ACTIONS:-}" ] \
    || die "UNSAFE_SWITCH_BEFORE_READY is a drill: staging only, by hand only."
fi

bg_init "$ENVIRONMENT"

STARTED=$(date +%s)
elapsed() { echo $(( $(date +%s) - STARTED )); }

ACTIVE="$(bg_active)"                       # "" on the first Blue-Green release
if [ -n "$ACTIVE" ]; then TARGET="$(bg_other "$ACTIVE")"; else TARGET="blue"; fi
PREVIOUS_IMAGE=""
[ -z "$ACTIVE" ] || PREVIOUS_IMAGE="$(bg_image "$ACTIVE")"
# Was the serving version healthy BEFORE we touched anything? If it was not,
# step 5 cannot blame the migration.
ACTIVE_WAS_READY=0
if [ -n "$ACTIVE" ] && [ "$(bg_http "$(bg_url "$ACTIVE")/healthz/ready")" = "200" ]; then ACTIVE_WAS_READY=1; fi

say "Releasing to $ENVIRONMENT"
echo "      image      $IMAGE_REF"
echo "      serving    ${ACTIVE:-nothing yet (first Blue-Green release)}${PREVIOUS_IMAGE:+  ${PREVIOUS_IMAGE#*@}}"
echo "      new colour $TARGET  ($(bg_url "$TARGET"), not public)"
[ "$INJECT" = "none" ] || echo "      DRILL      INJECT=$INJECT - the new colour is deliberately broken"

# --- 1. Pull exactly these bytes --------------------------------------------
say "1. Pull by digest"
docker pull "$IMAGE_REF" >/dev/null || die "cannot pull $IMAGE_REF - is the package public?"
ok "pulled"

# --- 2. The database must be up before anything touches it -------------------
say "2. Database up"
bg_compose up -d --wait sqlserver || die "the database did not become healthy"
ok "sqlserver healthy"

sql() {
  # shellcheck disable=SC2016  # expanded by the shell INSIDE the container
  bg_compose exec -T sqlserver bash -c \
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
  bg_compose exec -T sqlserver mkdir -p /var/opt/mssql/backup || die "cannot create the backup folder"
  sql "BACKUP DATABASE [$DATABASE] TO DISK = N'$backup' WITH INIT, FORMAT, CHECKSUM" >/dev/null \
    || die "BACKUP failed - nothing has been changed, stopping here"
  sql "RESTORE VERIFYONLY FROM DISK = N'$backup' WITH CHECKSUM" >/dev/null \
    || die "the backup file cannot be read back - stopping before the migration"
  ok "backup verified: $backup"
  # shellcheck disable=SC2016  # expanded by the shell INSIDE the container
  bg_compose exec -T sqlserver bash -c \
    'ls -1t /var/opt/mssql/backup/*-"$0"-*.bak 2>/dev/null | tail -n +"$1" | xargs -r rm -f --' \
    "$ENVIRONMENT" "$((KEEP_BACKUPS + 1))" || true
else
  backup="(none - first deployment, the database does not exist yet)"
  ok "no database yet - nothing to back up"
fi

# --- 4. MIGRATE - with the bundle that is inside the NEW image ---------------
say "4. Migrate"
if [ "$TARGET" = "blue" ]; then export IMAGE_BLUE="$IMAGE_REF"; else export IMAGE_GREEN="$IMAGE_REF"; fi
if [ "${MIGRATE_ON_STARTUP:-false}" = "true" ]; then
  echo "WARN  MIGRATE_ON_STARTUP=true - the bundle is skipped; the application migrates itself when it starts."
elif ! bg_compose run --rm -T --no-deps --entrypoint /app/efbundle "api-$TARGET"; then
  echo "      The schema may be partly changed. The backup taken above is:" >&2
  echo "      $backup" >&2
  die "the migration failed - the new version was NOT started; $ENVIRONMENT still runs ${ACTIVE:-nothing}"
else
  ok "schema is up to date"
fi

# --- 5. The version still serving must have survived the migration -----------
# This is Session 10's rule, checked on the real thing: the old version is not
# a test container any more - it is serving the users, right now, on the new schema.
if [ -n "$ACTIVE" ] && [ "$ACTIVE_WAS_READY" = "1" ]; then
  say "5. The version still serving ($ACTIVE) on the new schema"
  bash "$SMOKE" "$(bg_url "$ACTIVE")" --timeout 60 \
    || die "the version users are on right now FAILS on the new schema. The migration is not backward compatible. Nothing was switched. Restore: $backup"
  ok "$ACTIVE still works - rolling back to it stays possible"
elif [ -n "$ACTIVE" ]; then
  say "5. (skipped - $ACTIVE was already unhealthy before this release started)"
else
  say "5. (skipped - nothing is serving yet)"
fi

# --- release drills: break the NEW colour on purpose -------------------------
case "$INJECT" in
  ready) if [ "$TARGET" = "blue" ]; then export DB_PASSWORD_BLUE="wrong-on-purpose"; else export DB_PASSWORD_GREEN="wrong-on-purpose"; fi ;;
  smoke) if [ "$TARGET" = "blue" ]; then export CHAOS_PERCENT_BLUE=100; else export CHAOS_PERCENT_GREEN=100; fi ;;
  late)  if [ "$TARGET" = "blue" ]; then export CHAOS_PERCENT_BLUE=100 CHAOS_AFTER_BLUE="$CHAOS_AFTER"
         else export CHAOS_PERCENT_GREEN=100 CHAOS_AFTER_GREEN="$CHAOS_AFTER"; fi ;;
esac

# Discard the new colour. Traffic is where it was.
abandon() {
  echo "---- last 30 log lines of $TARGET ----" >&2
  docker logs --tail 30 "$(bg_cid "api-$TARGET" all)" >&2 2>/dev/null || true
  bg_stop "$TARGET" || true
  echo >&2
  echo "ROLLBACK  trigger: $1" >&2
  echo "          traffic never left ${ACTIVE:-(nothing was serving)} - no user saw the new version" >&2
  echo "          detected after $(elapsed)s" >&2
  exit 1
}

# --- 6. Start the new version as the idle colour ------------------------------
say "6. Start $TARGET (idle - users are still on ${ACTIVE:-nothing})"
bg_start "$TARGET" "$IMAGE_REF" || die "cannot start $TARGET"
ok "$TARGET started"

if [ "${UNSAFE_SWITCH_BEFORE_READY:-0}" = "1" ]; then
  say "!! DRILL - WRONG ORDER: switching to $TARGET BEFORE it is ready"
  BG_FORCE=1 bg_switch "$TARGET" || true
fi

# --- 7. Wait for readiness - poll, never sleep a fixed time ------------------
say "7. Wait for $TARGET to be ready (up to ${READY_TIMEOUT}s)"
bg_wait_ready "$TARGET" "$READY_TIMEOUT" || abandon "readiness timeout (${READY_TIMEOUT}s)"
ok "$TARGET ready"

# --- 8. Smoke test the new colour - BEFORE any user is sent to it ------------
say "8. Smoke test $TARGET on its own port"
bash "$SMOKE" "$(bg_url "$TARGET")" --timeout 60 || abandon "smoke test red on $TARGET"
ok "$TARGET passes the smoke test"

# --- 9. SWITCH ----------------------------------------------------------------
say "9. Switch traffic: ${ACTIVE:-nothing} -> $TARGET"
bg_switch "$TARGET" || abandon "the proxy would not switch"
SWITCHED=$(elapsed)
ok "all traffic on $BASE_URL goes to $TARGET (nginx reload - no connection dropped)"

# --- 10. Watch real traffic through the proxy ---------------------------------
say "10. Watch $BASE_URL for ${VERIFY_SECONDS}s"
errors=0; total=0
deadline=$(( $(date +%s) + VERIFY_SECONDS ))
while [ "$(date +%s)" -lt "$deadline" ]; do
  code="$(bg_http "$BASE_URL/api/products?page=1&pageSize=1" 5)"
  total=$((total + 1))
  case "$code" in 5??|000) errors=$((errors + 1)); echo "      $(date +%H:%M:%S)  $code  <-- a user saw this" ;; esac
  [ "$errors" -lt "$MAX_ERRORS" ] || break
  sleep 1
done

if [ "$errors" -ge "$MAX_ERRORS" ]; then
  DETECTED=$(elapsed)
  echo >&2
  echo "ROLLBACK  trigger: $errors server error(s) in $total request(s) after the switch" >&2
  if [ -n "$ACTIVE" ]; then
    if BG_FORCE=1 bg_switch "$ACTIVE"; then
      RECOVERED=$(elapsed)
      bg_stop "$TARGET" || true
      echo "          traffic switched BACK to $ACTIVE  ${PREVIOUS_IMAGE#*@}" >&2
      echo "          bad version served users for $((DETECTED - SWITCHED))s" >&2
      echo "          detected after ${DETECTED}s, recovered after ${RECOVERED}s (from the start of the release)" >&2
    else
      echo "          SWITCHING BACK FAILED - $ENVIRONMENT needs a person, now." >&2
    fi
  else
    echo "          there is no previous colour to go back to (first Blue-Green release)." >&2
  fi
  exit 1
fi
ok "$total request(s), $errors server error(s)"

# --- 11. Keep the way back ----------------------------------------------------
say "RELEASED  $ENVIRONMENT  ${IMAGE_REF#*@}"
echo "      active   $TARGET"
if [ -n "$ACTIVE" ]; then
  echo "      standby  $ACTIVE  ${PREVIOUS_IMAGE#*@}   <- still running: the way back"
  echo "      rollback bash scripts/bluegreen.sh switch $ENVIRONMENT $ACTIVE"
fi
echo "      backup   $backup"
echo "      took     $(elapsed)s"
