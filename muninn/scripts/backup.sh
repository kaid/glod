#!/bin/sh
# Consistent backup of a running or stopped Muninn instance:
# SQLite online backup + uploads archive + muninn.toml (when present).
#
# Usage: scripts/backup.sh [output_dir]
# Env (or muninn.toml values, or defaults):
#   MUNINN_CONFIG  muninn.toml
#   MUNINN_DB      muninn.db
#   MUNINN_UPLOADS uploads
#   MUNINN_ANALYTICS_DB  analytics.db (next to MUNINN_DB by default)
set -eu
umask 077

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

if [ ! -f "$DB" ]; then
  echo "backup: database not found: $DB" >&2
  exit 1
fi
if ! command -v sqlite3 >/dev/null 2>&1; then
  echo "backup: sqlite3 CLI is required" >&2
  exit 1
fi

STAMP="$(date +%Y%m%d-%H%M%S)"
OUT_DIR="${1:-backups/muninn-$STAMP}"
mkdir -p "$OUT_DIR"

# `.backup` uses the SQLite online backup API, so this is safe while Muninn runs
# in WAL mode and never copies a half-written database.
sqlite3 "$DB" ".backup '$OUT_DIR/muninn.db'"
BACKUP_FILES="muninn.db"
ANALYTICS_BACKED_UP=0
if [ -f "$ANALYTICS_DB" ]; then
  sqlite3 "$ANALYTICS_DB" ".backup '$OUT_DIR/analytics.db'"
  BACKUP_FILES="$BACKUP_FILES analytics.db"
  ANALYTICS_BACKED_UP=1
fi

if [ -f "$CONFIG" ]; then
  cp "$CONFIG" "$OUT_DIR/muninn.toml"
fi
if [ -d "$UPLOADS" ]; then
  tar -czf "$OUT_DIR/uploads.tar.gz" -C "$UPLOADS" .
else
  echo "backup: no local uploads directory ($UPLOADS); skipping uploads (S3 backend?)"
fi

cat > "$OUT_DIR/manifest.txt" <<MANIFEST
created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
database=$DB
analytics_db=$ANALYTICS_DB
analytics_included=$ANALYTICS_BACKED_UP
uploads=$UPLOADS
config=$CONFIG
MANIFEST

if command -v sha256sum >/dev/null 2>&1; then
  (cd "$OUT_DIR" && sha256sum $BACKUP_FILES uploads.tar.gz muninn.toml 2>/dev/null || true) > "$OUT_DIR/SHA256SUMS"
elif command -v shasum >/dev/null 2>&1; then
  (cd "$OUT_DIR" && shasum -a 256 $BACKUP_FILES uploads.tar.gz muninn.toml 2>/dev/null || true) > "$OUT_DIR/SHA256SUMS"
fi

echo "backup: wrote $OUT_DIR"
