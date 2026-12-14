#!/bin/bash
# Railway entrypoint for DefectDojo: one image, two services.
#   DD_ROLE=web     upstream's initializer (migrations, first admin, fixtures), then uWSGI
#                   serving HTTP on $PORT, static files included (no nginx service)
#   DD_ROLE=worker  Celery worker with the beat scheduler embedded
# It starts as root only to prepare the volume, then runs everything as upstream's
# defectdojo user (uid 1001). Anything that would stop it at startup shows a notice page
# on $PORT (web) or waits with the reason in the logs (worker), so the deploy doesn't
# restart in a loop.
set -u
set -o pipefail
cd /app || exit 1

R=/usr/local/share/railway
ROLE="${DD_ROLE:-web}"
export PORT="${PORT:-8080}"
APP_UID=1001
APP_GID=1337
DATA=/data
NOTICE_PID=
NOTICE_TEXT=
APP_PID=
export HOME=/tmp

log() { echo "railway: $*" >&2; }
as_app() { setpriv --reuid="$APP_UID" --regid="$APP_GID" --init-groups "$@"; }

stop_notice() {
  if [ -n "$NOTICE_PID" ]; then
    kill "$NOTICE_PID" 2>/dev/null
    wait "$NOTICE_PID" 2>/dev/null
    NOTICE_PID=
    NOTICE_TEXT=
  fi
}

# show_notice TITLE BODY: the notice page in the background while we keep retrying (web only)
show_notice() {
  [ "$ROLE" != worker ] || return 0
  if [ "$NOTICE_TEXT" = "$1|$2" ] && [ -n "$NOTICE_PID" ] && kill -0 "$NOTICE_PID" 2>/dev/null; then
    return 0
  fi
  stop_notice
  as_app python3 "$R/notice.py" "$PORT" "$1" "$2" &
  NOTICE_PID=$!
  NOTICE_TEXT="$1|$2"
}

# notice TITLE BODY: stop here until a variable changes (which redeploys the service)
notice() {
  log "$1"
  printf '%s\n' "$2" | sed 's/^/railway:   /' >&2
  if [ "$ROLE" != worker ]; then
    stop_notice
    exec setpriv --reuid="$APP_UID" --regid="$APP_GID" --init-groups python3 "$R/notice.py" "$PORT" "$1" "$2"
  fi
  trap 'exit 0' TERM INT
  while :; do
    sleep 3600 &
    wait $!
    log "still stopped: $1"
  done
}

on_term() {
  stop_notice
  [ -n "$APP_PID" ] && kill -TERM "$APP_PID" 2>/dev/null && wait "$APP_PID" 2>/dev/null
  exit 0
}
trap on_term TERM INT

# --- memory: under the floor the kernel kills uWSGI or Celery mid-request, in a loop
limit=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)
mem_mb=0
case "$limit" in ''|max) ;; *[!0-9]*) ;; *) mem_mb=$((limit / 1024 / 1024)) ;; esac
if [ "$ROLE" = worker ]; then floor="${DD_MIN_MEMORY_MB:-300}"; else floor="${DD_MIN_MEMORY_MB:-400}"; fi
if [ "$mem_mb" -gt 0 ] && [ "$mem_mb" -lt "$floor" ] 2>/dev/null; then
  notice "not enough memory" "This service has ${mem_mb} MB of memory; DefectDojo's ${ROLE} needs at least ${floor} MB.
Raise the memory limit in the service's settings (or remove it), then redeploy."
fi

# --- variables: secrets, database and Redis addresses, site URL
if ! out=$(python3 "$R/check.py" vars 2>&1); then
  notice "$(head -n 1 <<<"$out")" "$(tail -n +2 <<<"$out")"
fi

# --- volume: uploaded files (finding images, attachments, risk acceptance proofs, threat
# models) live under DD_MEDIA_ROOT on the web service's volume
export DD_MEDIA_ROOT="${DD_MEDIA_ROOT:-$DATA/media}"
if [ "$ROLE" = web ]; then
  if ! grep -q " $DATA " /proc/mounts; then
    log "WARNING: no volume is mounted at $DATA, so uploaded files are lost at the next deploy. Add a volume at $DATA."
  fi
  mkdir -p "$DD_MEDIA_ROOT/threat"
  if [ "$(stat -c %u "$DD_MEDIA_ROOT")" != "$APP_UID" ]; then
    chown -R "$APP_UID:$APP_GID" "$DD_MEDIA_ROOT"
  fi
  chown "$APP_UID:$APP_GID" "$DD_MEDIA_ROOT/threat"
  if ! as_app touch "$DD_MEDIA_ROOT/.railway-write-test" 2>/dev/null; then
    notice "the data volume is not writable" "DefectDojo could not write to $DD_MEDIA_ROOT, where it keeps uploaded files.
Check the volume attached to this service (mount path $DATA)."
  fi
  rm -f "$DD_MEDIA_ROOT/.railway-write-test"

  # Host names Django answers to: the site's own, Railway's domain, the healthcheck's
  # Host header and localhost, plus anything listed in DD_ALLOWED_HOSTS (custom domains).
  site_host=$(python3 -c 'import os, urllib.parse as u; print(u.urlsplit(os.environ.get("DD_SITE_URL", "")).hostname or "")')
  DD_ALLOWED_HOSTS=$(printf '%s' "${DD_ALLOWED_HOSTS:-},$site_host,${RAILWAY_PUBLIC_DOMAIN:-},healthcheck.railway.app,localhost,127.0.0.1" \
    | tr ',' '\n' | sed 's/^ *//; s/ *$//' | awk 'NF && !seen[$0]++' | paste -sd, -)
  export DD_ALLOWED_HOSTS
else
  mkdir -p "$DD_MEDIA_ROOT" && chown "$APP_UID:$APP_GID" "$DD_MEDIA_ROOT"
fi

# --- wait_for db|redis: retry until it answers. Errors that need a fix (wrong password)
# keep retrying too, behind a notice page, so the app starts by itself once fixed.
wait_for() {
  local what=$1 out rc tries=0
  while :; do
    out=$(as_app python3 "$R/check.py" "$what" 2>&1)
    rc=$?
    if [ $rc -eq 0 ]; then
      CHECK_OUT=$out
      return 0
    fi
    [ $rc -eq 2 ] && notice "$(head -n 1 <<<"$out")" "$(tail -n +2 <<<"$out")"
    tries=$((tries + 1))
    if [ $tries -eq 1 ] || [ $((tries % 20)) -eq 0 ]; then
      log "$(head -n 1 <<<"$out"): $(tail -n +2 <<<"$out" | head -n 1)"
    fi
    # a few seconds of grace first: Postgres and Redis often start alongside us
    [ $tries -ge 3 ] && show_notice "$(head -n 1 <<<"$out")" "$(tail -n +2 <<<"$out")"
    if [ $tries -lt 12 ]; then sleep 5 & else sleep 15 & fi
    wait $!
  done
}

CHECK_OUT=
wait_for db
db_state=$CHECK_OUT
wait_for redis
stop_notice
log "Postgres and Redis answer ($db_state)"

users=$(sed -n 's/.*users=\([0-9]*\).*/\1/p' <<<"$db_state")
has_admin=$(sed -n 's/.*admin=\([01]\).*/\1/p' <<<"$db_state")
existing=$(sed -n 's/.*existing=\(.*\)$/\1/p' <<<"$db_state")

# ============================== worker ==============================
if [ "$ROLE" = worker ]; then
  # The web service applies migrations; start once the schema matches this release.
  tries=0
  until as_app python3 manage.py migrate --check >/dev/null 2>&1; do
    tries=$((tries + 1))
    if [ $tries -eq 1 ] || [ $((tries % 20)) -eq 0 ]; then
      log "waiting for the DefectDojo service to apply this release's migrations"
    fi
    sleep 15 &
    wait $!
  done
  log "starting the Celery worker (beat embedded)"
  as_app celery --app=dojo worker \
    --loglevel="${DD_CELERY_LOG_LEVEL:-INFO}" \
    --pool="${DD_CELERY_WORKER_POOL_TYPE:-solo}" \
    --concurrency="${DD_CELERY_WORKER_CONCURRENCY:-1}" \
    --beat --schedule=/tmp/celerybeat-schedule \
    --without-mingle --without-gossip &
  APP_PID=$!
  wait "$APP_PID"
  rc=$?
  log "the Celery worker exited with code $rc"
  exit "$rc"
fi

# ============================== web ==============================
# First admin. Upstream's initializer creates DD_ADMIN_USER with DD_ADMIN_PASSWORD, or
# with a random password printed to the deploy log when that is empty. On a database
# without accounts require both, so the admin is the deployer's from the first second.
if [ "${users:-0}" = 0 ]; then
  if ! out=$(python3 "$R/check.py" admin 2>&1); then
    notice "$(head -n 1 <<<"$out")" "$(tail -n +2 <<<"$out")"
  fi
  log "first boot: the admin account '${DD_ADMIN_USER}' is created from DD_ADMIN_USER / DD_ADMIN_PASSWORD"
elif [ "${has_admin:-0}" = 0 ] && [ -n "$existing" ]; then
  # Upstream decides "first boot" by whether DD_ADMIN_USER exists: a renamed variable would
  # create a second superuser and reload the initial fixtures over the system settings.
  log "DD_ADMIN_USER '${DD_ADMIN_USER:-}' is not an account here, but DefectDojo already has accounts: no new admin is created (the variable is read on the first boot only)"
  export DD_ADMIN_USER="$existing"
fi

log "running DefectDojo's initializer (migrations; on the first boot also the admin and initial data)"
if ! as_app python3 manage.py complete_initialization 2>&1 | tee /tmp/initializer.log >&2; then
  notice "the initializer failed" "$(grep -v -e '^ ' -e '^Traceback' -e '^During handling' -e '^$' /tmp/initializer.log | tail -n 3)
The deploy logs have the full output."
fi

# uWSGI sizing. Each process holds a full copy of DefectDojo (about 180 MB, more while it
# imports a scan), so the count follows the service's memory: 1 under ~0.9 GB, else 2.
# A process that grows past DD_UWSGI_RELOAD_ON_RSS_MB is replaced after its request.
procs="${DD_UWSGI_NUM_OF_PROCESSES:-auto}"
if [ "$procs" = auto ] || [ -z "$procs" ]; then
  if [ "$mem_mb" -gt 0 ] && [ "$mem_mb" -lt 900 ]; then procs=1; else procs=2; fi
fi
threads="${DD_UWSGI_NUM_OF_THREADS:-4}"
rss="${DD_UWSGI_RELOAD_ON_RSS_MB:-}"
if [ -z "$rss" ]; then
  rss=1024
  if [ "$mem_mb" -gt 0 ]; then
    rss=$(( (mem_mb - 120) / procs ))
    [ "$rss" -lt 250 ] && rss=250
    [ "$rss" -gt 1024 ] && rss=1024
  fi
fi
log "starting uWSGI on port $PORT: $procs process(es) x $threads threads, recycled above ${rss} MB"

# Upstream's access log format (the user comes from DefectDojo's middleware).
logformat='[pid: %(pid)|app: -|req: -/-] %(addr) (%(dd_user)) {%(vars) vars in %(pktsize) bytes} [%(ctime)] %(method) %(uri) => generated %(rsize) bytes in %(msecs) msecs (%(proto) %(status)) %(headers) headers in %(hsize) bytes (%(switches) switches on core %(core))'

# --http: uWSGI's own HTTP router on $PORT (Railway's edge terminates TLS).
# Connection: close: the router closes the connection after each response without saying
# so, and Railway's edge reuses connections, which gave occasional 502s on linkding's
# uWSGI ("proxy closed idle connection"). Saying it on every response stops the reuse.
# --lazy-apps: each worker loads DefectDojo itself. Otherwise the master loads it first and
# the master and the HTTP router (forked from it) keep ~80 MB of it that nobody uses; on
# Railway's 0.5 GB that difference let a scan import push the worker into the OOM killer.
# --static-map: the CSS/JS that upstream's nginx image serves, copied into this image.
# --http-timeout: big scan imports run inside the request (upstream's nginx allows 30 min).
# --log-x-forwarded-for: log the visitor (Railway puts it first), not Railway's edge.
# shellcheck disable=SC2086
as_app uwsgi \
  --master --lazy-apps --die-on-term --need-app --enable-threads --vacuum \
  --http "0.0.0.0:${PORT}" --http-timeout "${DD_UWSGI_HTTP_TIMEOUT:-900}" \
  --processes "$procs" --threads "$threads" \
  --wsgi dojo.wsgi:application \
  --buffer-size "${DD_UWSGI_BUFFER_SIZE:-32768}" \
  --static-map /static=/app/static --mime-file /etc/mime.types \
  --add-header "Connection: close" \
  --reload-on-rss "$rss" \
  --ignore-sigpipe --ignore-write-errors --disable-write-exception \
  --log-x-forwarded-for --logformat "$logformat" \
  ${DD_UWSGI_EXTRA_ARGS:-} &
APP_PID=$!
started=$(date +%s)
wait "$APP_PID"
rc=$?
APP_PID=
if [ $(( $(date +%s) - started )) -lt 120 ]; then
  notice "uWSGI stopped right after starting" "uWSGI exited with code $rc within two minutes of starting.
The deploy logs say why; check any DD_ variable you added or changed."
fi
log "uWSGI exited with code $rc"
exit "$rc"
