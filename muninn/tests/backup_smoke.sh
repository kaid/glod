#!/bin/sh
# Backup/restore roundtrip smoke for scripts/backup.sh + scripts/restore.sh.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/data/uploads" "$T/restored"
printf 'hello image' > "$T/data/uploads/pic.png"
printf 'site_name = "Backup Site"\ndb = "app.db"\nuploads = "uploads"\n' > "$T/data/muninn.toml"
sqlite3 "$T/data/app.db" "PRAGMA journal_mode=WAL; CREATE TABLE t(x TEXT); INSERT INTO t VALUES ('backup-row');"
sqlite3 "$T/data/analytics.db" "PRAGMA journal_mode=WAL; CREATE TABLE pv(x TEXT); INSERT INTO pv VALUES ('analytics-row');"
(cd "$T/data" && MUNINN_CONFIG="$T/data/muninn.toml" "$ROOT/scripts/backup.sh" "$T/backup" >/dev/null)
[ -f "$T/backup/muninn.db" ]
[ -f "$T/backup/analytics.db" ]
[ -f "$T/backup/uploads.tar.gz" ]
[ -f "$T/backup/muninn.toml" ]
[ -f "$T/backup/manifest.txt" ]
[ -f "$T/backup/SHA256SUMS" ]
(cd "$T/restored" && MUNINN_CONFIG="$T/restored/muninn.toml" MUNINN_DB="$T/restored/app.db" MUNINN_UPLOADS="$T/restored/uploads" "$ROOT/scripts/restore.sh" "$T/backup" >/dev/null)
[ "$(sqlite3 "$T/restored/app.db" 'SELECT x FROM t;')" = "backup-row" ]
[ "$(cat "$T/restored/uploads/pic.png")" = "hello image" ]
[ "$(sqlite3 "$T/restored/analytics.db" 'SELECT x FROM pv;')" = "analytics-row" ]
grep -q 'Backup Site' "$T/restored/muninn.toml"
if (cd "$T/restored" && MUNINN_CONFIG="$T/restored/muninn.toml" MUNINN_DB="$T/restored/app.db" MUNINN_UPLOADS="$T/restored/uploads" "$ROOT/scripts/restore.sh" "$T/backup" >/dev/null 2>&1); then
  echo "backup smoke: restore should refuse to overwrite without --force" >&2
  exit 1
fi
(cd "$T/restored" && MUNINN_CONFIG="$T/restored/muninn.toml" MUNINN_DB="$T/restored/app.db" MUNINN_UPLOADS="$T/restored/uploads" "$ROOT/scripts/restore.sh" "$T/backup" --force >/dev/null)
echo "backup smoke: OK"
