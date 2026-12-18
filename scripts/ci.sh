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

echo "== Muninn API smoke"
(cd "$MUNINN" && node tests/api_smoke.mjs ./build/app)
echo "== Muninn S3 storage smoke"
(cd "$MUNINN" && node tests/storage_s3_test.mjs ./build/app)
echo "== Muninn UI smoke"
(cd "$MUNINN" && node tests/ui_smoke.mjs ./build/app)

echo "ci: OK"
