#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Render the desktop and every native application to PNG files on this host,
# without a VM, for reviewing design changes:
#
#   desktop/tools/screenshot-gallery.sh OUTPUT-DIR [NAME...]
#   desktop/tools/screenshot-gallery.sh --compare BEFORE-DIR AFTER-DIR
#
# NAME limits the run to some shots (desktop, start-menu, files, settings...).
# To compare two revisions, run the script from a worktree of each into two
# directories, then --compare them: it writes AFTER-DIR/../compare.html with
# each shot side by side. Keep the output outside the repository.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
v=${V:-v}
if [ "${1:-}" = --compare ]; then
	[ "$#" -eq 3 ] || { echo "usage: $0 --compare BEFORE-DIR AFTER-DIR" >&2; exit 2; }
	exec sh "$root/build-support/run-v-tool.sh" "$root/desktop/tools/gallery_compare.v" "$2" "$3"
fi
[ "$#" -ge 1 ] || { echo "usage: $0 OUTPUT-DIR [NAME...]" >&2; exit 2; }
output=$1
shift
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
# The ui2 the desktop is built with, chosen as build-desktop-aarch64.sh does.
if [ -n "${VINIX_UI2_SOURCE:-}" ]; then
	ui2=$VINIX_UI2_SOURCE
elif [ -f "$root/../ui2/v.mod" ]; then
	ui2=$root/../ui2
else
	ui2=$root/third_party/ui2
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
# The overlay excludes AppKit, including its bounds provider; supply the
# headless bridge on a macOS host too, as test-window-experience.sh does.
sed 's/(linux || vinix)/(linux || vinix || macos)/' \
	"$root/desktop/tools/ui2_headless_bounds.v" > "$work/headless_bounds.v"
"$root/desktop/tools/stage_ui2" "$work/modules/ui2" "$ui2" "$work/headless_bounds.v"
mkdir "$work/ui"
"$root/desktop/tools/stage_app" "$work/ui" "$root/desktop" "$ui2/examples/calculator" >/dev/null
"$root/build-support/run-v-tool.sh" "$root/desktop/tools/native-utility-source.v" materialize "$work/ui"
"$root/desktop/tools/stage_host_gpu" "$work/ui" --v "$v"
rm -f "$work/ui/main.v"
cp "$root/desktop/tools/gallery/gallery.v" "$work/ui/gallery_main.v"
printf "Module { name: 'gallery' }\n" > "$work/ui/v.mod"
echo "==> Building the gallery"
"$v" -nocache -gc none -manualfree -enable-globals -d ui2_headless -d vinix_gallery \
	-path "@vlib|$work/modules|@vmodules|$root|$root/third_party|$root/tools/accounts" \
	-o "$work/gallery" "$work/ui" >"$work/build.log" 2>&1 || {
	grep -v 'notice:\|warning:' "$work/build.log" >&2
	exit 1
}
# A fixture account owns what the apps save (see desktop_session_identity).
mkdir -p "$work/home"
echo "==> Rendering into $output"
VINIX_GALLERY_HOME="$work/home" "$work/gallery" "$output" "$@"
