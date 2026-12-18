#!/usr/bin/env bash
# Cross-repo CI: Huginn, Runes, Andvari and Muninn checks.
set -euo pipefail
GARDEN="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HUGINN="$GARDEN/huginn"
RUNES="$GARDEN/runes"
ANDVARI="$GARDEN/andvari"
MUNINN="$GARDEN/muninn"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"; rm -f "$MUNINN/muninn.toml"' EXIT

echo "== Huginn tests"
(cd "$HUGINN" && odin test tests -vet)

echo "== Runes tests + CLI"
(cd "$RUNES" && odin test tests -vet && odin build cli -out:bin/rune)

echo "== Andvari tests"
(cd "$ANDVARI" && odin test tests -vet)

echo "== Build Huginn compiler + Muninn"
(cd "$HUGINN" && odin build compiler/huginc -out:"$tmp/huginc")
(cd "$MUNINN" && "$tmp/huginc" build .)
echo "== Wasm size budget"
(cd "$HUGINN" && ./scripts/wasm_size_report.sh "$MUNINN")
raw=$(wc -c < "$MUNINN/gen/app.wasm" | tr -d ' ')
gz=$(gzip -9 -c "$MUNINN/gen/app.wasm" | wc -c | tr -d ' ')
if [ "$raw" -gt 110000 ] || [ "$gz" -gt 32000 ]; then
  echo "wasm size budget exceeded: raw=$raw gz=$gz (budget 110000/32000)" >&2
  exit 1
fi

echo "== Muninn API smoke"
(cd "$MUNINN" && node tests/api_smoke.mjs ./build/app)
echo "== Muninn S3 storage smoke"
(cd "$MUNINN" && node tests/storage_s3_test.mjs ./build/app)
echo "== Muninn UI smoke"
(cd "$MUNINN" && node tests/ui_smoke.mjs ./build/app)

echo "ci: OK"
