#!/bin/sh
# Consistent SQLite online backup for a running or stopped Muninn instance.
# Usage: scripts/backup.sh [output.sqlite3]
set -eu
DB="${MUNINN_DB:-muninn.db}"
OUT="${1:-muninn-backup-$(date +%Y%m%d-%H%M%S).sqlite3}"
if [ ! -f "$DB" ]; then
  echo "backup: database not found: $DB" >&2
  exit 1
fi
sqlite3 "$DB" ".backup '$OUT'"
echo "backup: wrote $OUT"
