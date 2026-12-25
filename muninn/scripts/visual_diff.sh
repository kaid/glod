#!/bin/sh
# Visual regression helper for Muninn workspace/public screenshots.
#
# Usage:
#   scripts/visual_diff.sh --update [baseline_dir]   # run UI smoke and save baseline
#   scripts/visual_diff.sh <baseline_dir> [current_dir]
#
# Uses ImageMagick (`compare -metric RMSE`). Threshold is the normalized RMSE
# accepted per screenshot (default 0.01 = 1%).
set -eu

APP_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$APP_DIR"
SERVER_BIN="${SERVER_BIN:-./build/app}"
THRESHOLD="${VISUAL_THRESHOLD:-0.01}"

if [ "${1:-}" = "--update" ] || [ "${1:-}" = "-u" ]; then
	BASELINE="${2:-tests/shots-baseline}"
	rm -rf "$BASELINE"
	mkdir -p "$BASELINE"
	node tests/ui_smoke.mjs "$SERVER_BIN" "$BASELINE"
	uname -s -m > "$BASELINE/.platform"
	echo "visual_diff: baseline saved to $BASELINE"
	exit 0
fi

BASELINE="${1:-tests/shots-baseline}"
CURRENT="${2:-}"
CLEANUP=""
if [ ! -d "$BASELINE" ]; then
	echo "visual_diff: baseline dir not found: $BASELINE (run with --update first)" >&2
	exit 2
fi
if [ -f "$BASELINE/.platform" ] && [ "${VISUAL_ALLOW_PLATFORM_DIFF:-0}" != "1" ]; then
	BASE_PLATFORM="$(cat "$BASELINE/.platform")"
	CUR_PLATFORM="$(uname -s -m)"
	if [ "$BASE_PLATFORM" != "$CUR_PLATFORM" ]; then
		echo "visual_diff: skipping baseline from $BASE_PLATFORM on $CUR_PLATFORM (set VISUAL_ALLOW_PLATFORM_DIFF=1 to force)"
		exit 0
	fi
fi
if [ -z "$CURRENT" ]; then
	CURRENT="$(mktemp -d "${TMPDIR:-/tmp}/muninn-shots.XXXXXX")"
	CLEANUP="$CURRENT"
	node tests/ui_smoke.mjs "$SERVER_BIN" "$CURRENT"
fi

COMPARE="$(command -v magick >/dev/null 2>&1 && echo 'magick compare' || command -v compare || true)"
if [ -z "$COMPARE" ]; then
	echo "visual_diff: ImageMagick compare not found" >&2
	exit 2
fi

fail=0
count=0
for base in "$BASELINE"/*.png; do
	[ -f "$base" ] || continue
	name="$(basename "$base")"
	cur="$CURRENT/$name"
	count=$((count + 1))
	if [ ! -f "$cur" ]; then
		echo "MISSING $name"
		fail=1
		continue
	fi
	out="$($COMPARE -metric RMSE "$base" "$cur" null: 2>&1 || true)"
	norm="$(printf '%s\n' "$out" | sed -n 's/.*(\([0-9.eE+-]*\)).*/\1/p')"
	if [ -z "$norm" ]; then norm="1"; fi
	# awk comparison avoids shell float issues.
	if awk -v a="$norm" -v b="$THRESHOLD" 'BEGIN { exit !(a > b) }'; then
		echo "DIFF $name rmse=$norm threshold=$THRESHOLD ($out)"
		fail=1
	else
		echo "OK   $name rmse=$norm"
	fi
done

if [ "$count" -eq 0 ]; then
	echo "visual_diff: no baseline PNGs in $BASELINE" >&2
	fail=1
fi
if [ -n "$CLEANUP" ]; then rm -rf "$CLEANUP"; fi
if [ "$fail" -ne 0 ]; then exit 1; fi
echo "visual_diff: $count screenshots within threshold ($THRESHOLD)"
