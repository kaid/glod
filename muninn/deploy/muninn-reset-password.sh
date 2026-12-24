#!/bin/sh
# Safe production wrapper for Muninn's CLI password reset.
# Loads MUNINN_CONFIG / MUNINN_DB from /etc/muninn/muninn.env, then runs the
# reset as the service user so SQLite WAL/file ownership stays consistent.
#
# Usage: muninn-reset-password <username> <new-password>
set -eu

if [ "$#" -lt 2 ]; then
  echo "usage: muninn-reset-password <username> <new-password>" >&2
  exit 2
fi

ENV_FILE="${MUNINN_ENV_FILE:-/etc/muninn/muninn.env}"
read_env() {
  [ -f "$ENV_FILE" ] || return 0
  sed -n "s/^$1=//p" "$ENV_FILE" | head -n 1
}

CONFIG="${MUNINN_CONFIG:-$(read_env MUNINN_CONFIG)}"
[ -n "$CONFIG" ] || CONFIG="/var/lib/muninn/muninn.toml"
DB="${MUNINN_DB:-$(read_env MUNINN_DB)}"
[ -n "$DB" ] || DB="/var/lib/muninn/muninn.db"
UPLOADS="${MUNINN_UPLOADS:-$(read_env MUNINN_UPLOADS)}"
[ -n "$UPLOADS" ] || UPLOADS="/var/lib/muninn/uploads"

run_as="${MUNINN_RUN_AS:-muninn}"
if [ "$(id -u)" -eq 0 ] && id "$run_as" >/dev/null 2>&1; then
  exec runuser -u "$run_as" -- env \
    MUNINN_CONFIG="$CONFIG" MUNINN_DB="$DB" MUNINN_UPLOADS="$UPLOADS" \
    /usr/local/bin/muninn user reset-password "$1" "$2"
fi
exec env MUNINN_CONFIG="$CONFIG" MUNINN_DB="$DB" MUNINN_UPLOADS="$UPLOADS" \
  /usr/local/bin/muninn user reset-password "$1" "$2"
