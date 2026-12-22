#!/bin/sh
# Cold-start bootstrap for Muninn in the Garden monorepo.
#
# Builds huginc from the sibling huginn/ checkout if no compiler is already
# available, then runs `huginc build .` (or any huginc command):
#   scripts/bootstrap.sh build .
#   scripts/bootstrap.sh dev . --port 8090
set -eu

APP_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$APP_DIR/.." && pwd)"
HUGINN_DIR="${HUGINN_HOME:-$ROOT_DIR/huginn}"

cd "$APP_DIR"

HUGINC="${HUGINC:-}"
if [ -z "$HUGINC" ]; then
  if [ -x "$APP_DIR/.huginn/bin/huginc" ]; then
    HUGINC="$APP_DIR/.huginn/bin/huginc"
  elif command -v huginc >/dev/null 2>&1; then
    HUGINC="$(command -v huginc)"
  else
    if [ ! -f "$HUGINN_DIR/compiler/huginc/main.odin" ]; then
      echo "bootstrap: cannot find huginn/ next to muninn/ (expected $HUGINN_DIR/compiler/huginc); set HUGINN_HOME or HUGINC" >&2
      exit 1
    fi
    if ! command -v odin >/dev/null 2>&1; then
      echo "bootstrap: odin is required to build huginc (or set HUGINC to a prebuilt compiler)" >&2
      exit 1
    fi
    mkdir -p "$APP_DIR/.huginn/bin"
    (cd "$HUGINN_DIR" && odin build compiler/huginc -out:"$APP_DIR/.huginn/bin/huginc")
    HUGINC="$APP_DIR/.huginn/bin/huginc"
  fi
fi

if [ "$#" -eq 0 ]; then
  set -- build .
fi
exec "$HUGINC" "$@"
