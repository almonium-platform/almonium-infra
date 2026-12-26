#!/bin/bash
# Makes the postgres container anew while PgBouncer holds every query, so that an application
# waits a few seconds and nothing fails.
#
# A restart ends every open transaction, and PgBouncer then refuses logins for
# server_login_retry (15 s). PAUSE lets the open transactions finish and holds what comes
# after; RESUME lets it go. Measured on 26 December 2026 with twelve clients writing through
# PgBouncer: 614 errors over 15 seconds without it, none and a wait of 1.1 seconds with it.
#
# PAUSE waits for the longest open transaction and holds everybody else meanwhile, so it is
# given up after PAUSE_WAIT seconds and tried again later: the studio keeps transactions open
# for a minute at times. One script, and not one task for each step: a deploy whose connection
# drops between PAUSE and RESUME would leave every query waiting.
#
# PGPASSWORD is the admin's, for PgBouncer's console.
set -u

stack=${DB_STACK_DIR:-/opt/db}
postgres=${POSTGRES_CONTAINER:-postgres}
bouncer=${PGBOUNCER_CONTAINER:-pgbouncer}
admin=${DB_ADMIN_USER:-postgres}
wait=${PAUSE_WAIT:-8}
tries=${PAUSE_TRIES:-15}
between=${PAUSE_BETWEEN:-20}

console() {
  docker exec -e PGPASSWORD "$bouncer" timeout "$1" \
    psql -X -h 127.0.0.1 -p 6432 -U "$admin" pgbouncer -qc "$2"
}

resume() {
  local said
  for _ in 1 2 3 4 5; do
    said=$(console 10 RESUME 2>&1) && return 0
    case "$said" in *"not paused"*) return 0 ;; esac
    sleep 1
  done
  echo "PgBouncer was not resumed, and every query waits: $said" >&2
  return 1
}

ready() { docker exec "$postgres" pg_isready -q -U "$admin"; }

# before anything is held: the image, and what is in memory written to disk, so that stopping is quick
docker compose --project-directory "$stack" pull --quiet postgres || exit 1
docker exec "$postgres" psql -X -U "$admin" -qc CHECKPOINT || exit 1

trap resume EXIT HUP INT TERM
held=
for try in $(seq 1 "$tries"); do
  since=$(date +%s%N)
  if console "$wait" PAUSE; then
    held=$try
    break
  fi
  resume || exit 1
  sleep "$between"
done
if [ -z "$held" ]; then
  echo "Postgres was not restarted: transactions stayed open through $tries tries of $wait seconds." \
    "Run it again at a quieter time, or with postgres_restart_unheld=true, which fails what is open." >&2
  exit 1
fi

docker compose --project-directory "$stack" up -d --no-deps postgres || exit 1
for _ in $(seq 1 240); do
  ready && break
  sleep 0.5
done
ready || { echo "Postgres was not ready two minutes after its container was made anew." >&2; exit 1; }

trap - EXIT HUP INT TERM
resume || exit 1
tenths=$(( ($(date +%s%N) - since) / 100000000 ))
echo "Postgres restarted at try $held; queries waited $((tenths / 10)).$((tenths % 10)) seconds."
