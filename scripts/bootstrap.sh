#!/bin/sh
# Cold-start bootstrap for a standalone checkout of Muninn.
#
# If a compiled huginc is not already available, this clones the pinned Huginn
# revision from huginn.lock into .huginn/cache and builds compiler/huginc.
# With no arguments it runs `huginc build .`; pass any huginc command, e.g.:
#   scripts/bootstrap.sh build .
#   scripts/bootstrap.sh dev . --port 8090
set -eu

APP_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$APP_DIR"

lock_value() {
  [ -f "$APP_DIR/huginn.lock" ] || return 1
  awk -v dep="$1" -v key="$2" '
    /^[[:space:]]*\[/ {
      sec = $0
      gsub(/^[[:space:]]*\[|\][[:space:]]*$/, "", sec)
      next
    }
    sec == "dep." dep {
      line = $0
      eq = index(line, "=")
      if (eq > 0) {
        k = substr(line, 1, eq - 1)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
        if (k == key) {
          v = substr(line, eq + 1)
          gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
          gsub(/^"|"$/, "", v)
          print v
          exit
        }
      }
    }
  ' "$APP_DIR/huginn.lock"
}

HUGINC="${HUGINC:-}"
if [ -z "$HUGINC" ]; then
  if [ -x "$APP_DIR/.huginn/bin/huginc" ]; then
    HUGINC="$APP_DIR/.huginn/bin/huginc"
  elif command -v huginc >/dev/null 2>&1; then
    HUGINC="$(command -v huginc)"
  else
    if ! command -v odin >/dev/null 2>&1; then
      echo "bootstrap: odin is required to build huginc (or prebuild .huginn/bin/huginc / set HUGINC)" >&2
      exit 1
    fi
    SRC="$APP_DIR/.huginn/vendor/huginn"
    if [ ! -d "$SRC/core" ]; then
      if ! command -v git >/dev/null 2>&1; then
        echo "bootstrap: git is required to fetch Huginn dependencies" >&2
        exit 1
      fi
      URL="$(lock_value huginn source || true)"
      REV="$(lock_value huginn rev || true)"
      URL="${URL#git+}"
      if [ -z "$URL" ] || [ -z "$REV" ]; then
        echo "bootstrap: huginn.lock needs [dep.huginn] source and rev" >&2
        exit 1
      fi
      SRC="$APP_DIR/.huginn/cache/huginn/$REV"
      if [ ! -d "$SRC/.git" ]; then
        rm -rf "$SRC"
        mkdir -p "$(dirname "$SRC")"
        git clone --quiet "$URL" "$SRC"
      fi
      git -C "$SRC" checkout --quiet "$REV"
    fi
    mkdir -p "$APP_DIR/.huginn/bin"
    (cd "$SRC" && odin build compiler/huginc -out:"$APP_DIR/.huginn/bin/huginc")
    HUGINC="$APP_DIR/.huginn/bin/huginc"
  fi
fi

if [ "$#" -eq 0 ]; then
  set -- build .
fi
exec "$HUGINC" "$@"
