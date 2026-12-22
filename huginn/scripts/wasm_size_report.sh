#!/usr/bin/env bash
# Inspect the generated wasm bundle: size, sections, interactive routes and hydrate code size.
set -euo pipefail
project="${1:-.}"
wasm="$project/gen/app.wasm"
if [[ ! -f "$wasm" ]]; then
  echo "missing $wasm (build the project first)" >&2
  exit 1
fi
raw=$(wc -c < "$wasm" | tr -d ' ')
gz=$(gzip -9 -c "$wasm" | wc -c | tr -d ' ')
echo "wasm: raw ${raw} bytes, gzip ${gz} bytes"
if command -v wasm-tools >/dev/null 2>&1; then
  wasm-tools objdump "$wasm" | grep -E 'type |func |table |memory |global |export |element |code +|data +' || true
fi
if [[ -f "$project/gen/app/app_ssr.gen.odin" ]]; then
  grep -m1 'HUGINN_INTERACTIVE_JS ::' "$project/gen/app/app_ssr.gen.odin" || true
fi
if command -v find >/dev/null 2>&1; then
  find "$project/gen" -name '*_hydrate.gen.odin' -print0 2>/dev/null | xargs -0 wc -l 2>/dev/null | tail -n +1 || true
fi
