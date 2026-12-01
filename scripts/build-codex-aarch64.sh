#!/bin/bash
# Stage the ARM64/musl Codex layer and its optional guest smoke test.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${VINIX_CODEX_BUILD_DIR:-$SCRIPT_DIR/build-aarch64-codex}"
STAGING="$BUILD_DIR/staging"

unset VINIX_CODEX_STAGING
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/stage-codex.v" \
    aarch64 "$STAGING" "$BUILD_DIR"
"$SCRIPT_DIR/build-support/build-validation-guest" --arch aarch64 --static \
    --output "$STAGING/root/codex-smoke"
