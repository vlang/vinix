#!/bin/sh
# Build a small Vinix desktop disk for QEMU running inside Vinix.
set -eu
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
exec "$repo/build-support/run-v-tool.sh" "$repo/build-support/nested-desktop-disk.v" "$@"
