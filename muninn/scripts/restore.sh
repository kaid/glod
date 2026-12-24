#!/bin/sh
# Restore a Muninn backup produced by scripts/backup.sh.
#
# Usage: scripts/restore.sh <backup_dir> [--force]
# Env (same targets as backup.sh):
#   MUNINN_CONFIG  muninn.toml
#   MUNINN_DB      muninn.db
#   MUNINN_UPLOADS uploads
#   MUNINN_ANALYTICS_DB  analytics.db (next to MUNINN_DB by default)
#
# Stop Muninn before restoring, then start it again afterwards.
set -eu
umask 077

if [ "$#" -lt 1 ]; then
  echo "usage: scripts/restore.sh <backup_dir> [--force]" >&2
  exit 2
fi
BACKUP="$1"
FORCE=0
if [ "${2:-}" = "--force" ]; then
  FORCE=1
fi

CONFIG="${MUNINN_CONFIG:-muninn.toml}"
toml_value() {
  [ -f "$CONFIG" ] || return 1
  awk -F= -v key="$1" '
    /^[[:space:]]*#/ || /^[[:space:]]*\[/ { next }
    {
      k = $1
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
      if (k == key) {
        v = substr($0, index($0, "=") + 1)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
        if (v ~ /^".*"$/) v = substr(v, 2, length(v) - 2)
        print v
        exit
      }
    }
  ' "$CONFIG"
}
DB="${MUNINN_DB:-$(toml_value db 2>/dev/null || true)}"
[ -n "$DB" ] || DB="muninn.db"
UPLOADS="${MUNINN_UPLOADS:-$(toml_value uploads 2>/dev/null || true)}"
[ -n "$UPLOADS" ] || UPLOADS="uploads"
DB_DIR="$(dirname "$DB")"
ANALYTICS_DB="${MUNINN_ANALYTICS_DB:-$DB_DIR/analytics.db}"
[ "$DB_DIR" = "." ] && ANALYTICS_DB="${MUNINN_ANALYTICS_DB:-analytics.db}"

if [ ! -f "$BACKUP/muninn.db" ]; then
  echo "restore: backup does not contain muninn.db: $BACKUP" >&2
  exit 1
fi
if [ -e "$DB" ] && [ "$FORCE" -ne 1 ]; then
  echo "restore: $DB already exists (use --force to overwrite)" >&2
  exit 1
fi

if command -v sha256sum >/dev/null 2>&1 && [ -f "$BACKUP/SHA256SUMS" ]; then
  (cd "$BACKUP" && sha256sum -c SHA256SUMS >/dev/null) || {
    echo "restore: SHA256SUMS check failed" >&2
    exit 1
  }
fi

mkdir -p "$(dirname "$DB")"
cp "$BACKUP/muninn.db" "$DB"
rm -f "$DB-wal" "$DB-shm"
if [ -f "$BACKUP/analytics.db" ]; then
  cp "$BACKUP/analytics.db" "$ANALYTICS_DB"
  rm -f "$ANALYTICS_DB-wal" "$ANALYTICS_DB-shm"
fi

if [ -f "$BACKUP/muninn.toml" ]; then
  mkdir -p "$(dirname "$CONFIG")"
  cp "$BACKUP/muninn.toml" "$CONFIG"
fi
if [ -f "$BACKUP/uploads.tar.gz" ]; then
  mkdir -p "$UPLOADS"
  tar -xzf "$BACKUP/uploads.tar.gz" -C "$UPLOADS"
fi

echo "restore: restored database $DB from $BACKUP"
[ -f "$BACKUP/analytics.db" ] && echo "restore: restored analytics $ANALYTICS_DB"
[ -f "$BACKUP/uploads.tar.gz" ] && echo "restore: restored uploads $UPLOADS"
[ -f "$BACKUP/muninn.toml" ] && echo "restore: restored config $CONFIG"
echo "restore: start Muninn again when ready"
