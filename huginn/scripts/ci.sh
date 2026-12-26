#!/usr/bin/env bash
# Cross-repo CI: Huginn, Runes, Andvari and Muninn checks.
set -euo pipefail
GARDEN="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HUGINN="$GARDEN/huginn"
RUNES="$GARDEN/runes"
ANDVARI="$GARDEN/andvari"
MUNINN="$GARDEN/muninn"

tmp="$(mktemp -d)"
# Never touch the developer's local muninn/muninn.toml; all tests run in temp dirs
# and pass MUNINN_CONFIG there explicitly.
trap 'rm -rf "$tmp"' EXIT
artifact_dir="${CI_ARTIFACT_DIR:-}"
if [[ -n "$artifact_dir" ]]; then
  mkdir -p "$artifact_dir"
fi

echo "== Huginn tests"
(cd "$HUGINN" && odin test tests -vet)

echo "== Runes tests + CLI"
(cd "$RUNES" && odin test tests -vet && mkdir -p bin && odin build cli -out:bin/rune)

echo "== Andvari tests"
(cd "$ANDVARI" && odin test tests -vet -collection:runes="$RUNES")

echo "== Build Huginn compiler + Muninn"
(cd "$HUGINN" && odin build compiler/huginc -out:"$tmp/huginc")
(cd "$MUNINN" && "$tmp/huginc" build .)
echo "== Huginn LSP smoke"
(cd "$HUGINN" && node tests/lsp_test.mjs "$tmp/huginc" "$HUGINN")
echo "== Wasm size budget"
if [[ -n "$artifact_dir" ]]; then
  (cd "$HUGINN" && ./scripts/wasm_size_report.sh "$MUNINN") | tee "$artifact_dir/wasm-size-report.txt"
else
  (cd "$HUGINN" && ./scripts/wasm_size_report.sh "$MUNINN")
fi
raw=$(wc -c < "$MUNINN/gen/app.wasm" | tr -d ' ')
gz=$(gzip -9 -c "$MUNINN/gen/app.wasm" | wc -c | tr -d ' ')
if [[ -n "$artifact_dir" ]]; then
  {
    echo "binary_bytes=$(wc -c < "$MUNINN/build/app" | tr -d ' ')"
    echo "wasm_raw_bytes=$raw"
    echo "wasm_gzip_bytes=$gz"
  } > "$artifact_dir/size-summary.txt"
fi
if [ "$raw" -gt 65000 ] || [ "$gz" -gt 22000 ]; then
  echo "wasm size budget exceeded: raw=$raw gz=$gz (budget 65000/22000)" >&2
  exit 1
fi

echo "== Muninn API smoke"
(cd "$MUNINN" && node tests/api_smoke.mjs ./build/app)
echo "== Muninn theme smoke"
(cd "$MUNINN" && node tests/theme_smoke.mjs ./build/app)
echo "== Muninn i18n smoke"
(cd "$MUNINN" && node tests/i18n_smoke.mjs ./build/app)
echo "== Muninn theme CDN smoke"
(cd "$MUNINN" && node tests/theme_cdn_test.mjs ./build/app)
echo "== Muninn S3 storage smoke"
(cd "$MUNINN" && node tests/storage_s3_test.mjs ./build/app)
echo "== Muninn QingStor S3 smoke"
(cd "$MUNINN" && node tests/storage_qingstor_test.mjs ./build/app)
echo "== Muninn backup/restore smoke"
(cd "$MUNINN" && sh tests/backup_smoke.sh)
echo "== Muninn telemetry smoke"
(cd "$MUNINN" && node tests/telemetry_smoke.mjs ./build/app)
echo "== Muninn UI smoke"
(cd "$MUNINN" && node tests/ui_smoke.mjs ./build/app)
echo "== Muninn visual regression"
if command -v magick >/dev/null 2>&1 || command -v compare >/dev/null 2>&1; then
  (cd "$MUNINN" && scripts/visual_diff.sh tests/shots-baseline)
else
  echo "visual_diff: ImageMagick missing; skipping"
fi

if [[ -n "$artifact_dir" ]]; then
  echo "ci artifacts: $artifact_dir"
fi
echo "ci: OK"
