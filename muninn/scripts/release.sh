#!/bin/sh
# Local release pipeline for Muninn.
#   scripts/release.sh [--skip-build] [--skip-visual] [--deploy [user@host]]
# Builds the local app, compares UI smoke screenshots against tests/shots-baseline,
# and optionally builds the Linux Docker binary and deploys it over SSH.
set -eu

APP_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$APP_DIR/.." && pwd)"
cd "$APP_DIR"

SKIP_BUILD="${RELEASE_SKIP_BUILD:-0}"
SKIP_VISUAL="${RELEASE_SKIP_VISUAL:-0}"
DEPLOY_TARGET="${RELEASE_DEPLOY_TARGET:-}"

while [ "$#" -gt 0 ]; do
	case "$1" in
		--skip-build) SKIP_BUILD=1; shift ;;
		--skip-visual) SKIP_VISUAL=1; shift ;;
		--deploy)
			shift
			if [ "$#" -gt 0 ] && [ "${1#-}" = "$1" ]; then DEPLOY_TARGET="$1"; shift; fi
			[ -n "$DEPLOY_TARGET" ] || DEPLOY_TARGET="oulu0r"
			;;
		*) echo "release: unknown argument: $1" >&2; exit 2 ;;
	esac
done

if [ "$SKIP_BUILD" != "1" ]; then
	HUGINC="${HUGINC:-}"
	if [ -z "$HUGINC" ]; then
		if [ -x "$APP_DIR/.huginn/bin/huginc" ]; then
			HUGINC="$APP_DIR/.huginn/bin/huginc"
		else
			mkdir -p "$APP_DIR/.huginn/bin"
			(cd "$ROOT_DIR/huginn" && odin build compiler/huginc -out:"$APP_DIR/.huginn/bin/huginc")
			HUGINC="$APP_DIR/.huginn/bin/huginc"
		fi
	fi
	echo "== release: build"
	"$HUGINC" build .
fi

if [ "$SKIP_VISUAL" != "1" ]; then
	echo "== release: visual regression"
	scripts/visual_diff.sh tests/shots-baseline
fi

if [ -n "$DEPLOY_TARGET" ]; then
	DOCKER="${DOCKER:-docker}"
	tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/muninn-release.XXXXXX")"
	cleanup() { rm -rf "$tmp_dir"; }
	trap cleanup EXIT
	DOCKERFILE="$APP_DIR/Dockerfile"
	# The dockerfile:1 frontend requires network access; strip it for local builds
	# when the frontend image is not cached.
	case "$(head -n 1 "$DOCKERFILE")" in
		'# syntax='*) tail -n +2 "$DOCKERFILE" > "$tmp_dir/Dockerfile" ; DOCKERFILE="$tmp_dir/Dockerfile" ;;
	esac
	DOCKERFILE="$(CDPATH= cd -- "$(dirname -- "$DOCKERFILE")" && pwd)/$(basename "$DOCKERFILE")"
	"$DOCKER" buildx build --platform linux/amd64 --target build -t muninn-build:amd64 -f "$DOCKERFILE" "$ROOT_DIR"
	"$DOCKER" run --rm --entrypoint cat muninn-build:amd64 /src/muninn/build/app > "$tmp_dir/muninn-linux-amd64"
	scp -q "$tmp_dir/muninn-linux-amd64" "$DEPLOY_TARGET:/tmp/muninn-new"
	ssh -o BatchMode=yes "$DEPLOY_TARGET" 'set -e; systemctl stop muninn.service; install -m 0755 -o root -g root /tmp/muninn-new /usr/local/bin/muninn; systemctl start muninn.service; sleep 2; systemctl is-active muninn.service; curl -s http://127.0.0.1:8085/healthz; echo; rm -f /tmp/muninn-new'
fi

echo "release: OK"
