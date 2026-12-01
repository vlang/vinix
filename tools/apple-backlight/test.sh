#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
v=${V:-v}
command -v "$v" >/dev/null 2>&1 || { echo 'ERROR: V is required.' >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
mkdir "$work/core" "$work/dart" "$work/iomfb"
cp "$root/kernel/gpu/dcp/backlight/core/core.v" "$root/tools/apple-backlight/core_test.v" "$work/core/"
cp "$root/kernel/gpu/dcp/dart_specifier.v" "$root/tools/apple-backlight/dart_specifier_test.v" "$work/dart/"
cp "$root/kernel/gpu/dcp/iomfb_rpc.v" "$root/tools/apple-backlight/iomfb_rpc_test.v" "$work/iomfb/"
"$v" -gc none -stats "$work/core/core_test.v"
"$v" -gc none -stats "$work/dart/dart_specifier_test.v"
"$v" -gc none -stats "$work/iomfb/iomfb_rpc_test.v"
