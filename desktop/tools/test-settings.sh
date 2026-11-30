#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# VFLAGS may select the compiler/backend/sanitizers. No C-only fallback.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
v=${V:-v}
# The ui2 the desktop is built with, chosen as build-desktop-aarch64.sh does.
if [ -n "${VINIX_UI2_SOURCE:-}" ]; then
    ui2=$VINIX_UI2_SOURCE
elif [ -f "$root/../ui2/v.mod" ]; then
    ui2=$root/../ui2
else
    ui2=$root/third_party/ui2
fi
command -v "$v" >/dev/null 2>&1 || { echo 'ERROR: V is required.' >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
mkdir "$work/clients"
for name in device_io.v platform.c.v backlight_client.v battery_client.v wifi_client.v power_client.v idle_timer.v scale.v settings_model.v preferences.v preferences.c.v; do
    cp "$root/desktop/$name" "$work/clients/"
done
cp "$root/desktop/libc_compat.h" "$work/clients/"
cp "$root/desktop/tools/tests/device_io_mock.v" "$work/clients/"
cp "$root/desktop/tools/tests/taskbar_status_mock.v" "$work/clients/"
for name in backlight_client battery_client wifi_client power_client idle_timer platform preferences clock_preferences power_preferences; do
    cp "$root/desktop/tools/tests/${name}_test.v" "$work/clients/"
    # Invoke the test file directly so older vtest runners cannot lose the
    # shell quoting around a module path containing '|'. V runs its tests.
    "$v" -nocache -gc none -enable-globals -stats \
        -path "@vlib|@vmodules|$root/kernel|$root|$root/third_party|$root/tools/accounts" "$work/clients/${name}_test.v"
done
if [ "${CLIENTS_ONLY:-0}" = 1 ]; then exit 0; fi
[ -f "$ui2/v.mod" ] || {
    echo 'ERROR: Settings UI tests require ui2 (VINIX_UI2_SOURCE, ../ui2 or third_party/ui2).' >&2; exit 1;
}
"$root/desktop/tools/stage_ui2" \
    "$work/modules/ui2" "$ui2" \
    "$root/desktop/tools/ui2_headless_bounds.v"
# Settings is a category of the whole desktop application now, so the UI tests
# build against the real thing rather than a hand-picked subset.
# Staged exactly as the real build stages it, including Calculator's ui2 model,
# so the tests build against the desktop that ships. main.v is then dropped: its
# fn main() would collide with the test runner's.
mkdir "$work/ui"
"$root/desktop/tools/stage_app" "$work/ui" "$root/desktop" \
    "$ui2/examples/calculator" >/dev/null
"$root/desktop/tools/stage_host_gpu" "$work/ui" --v "$v"
"$root/build-support/run-v-tool.sh" "$root/desktop/tools/native-utility-source.v" materialize "$work/ui"
rm -f "$work/ui/main.v"
cp "$root/desktop/tools/tests/settings_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/settings_search_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/settings_search_memory_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/settings_persistence_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/clock_settings_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/keyboard_layout_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/switcher_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/power_session_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/settings_power_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/settings_sidebar_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/pointer_speed_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/renderer_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/memory_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/i18n_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/heap_tracker.h" "$work/ui/"
# Both sets share fixture_app and element_named in one translation unit.
sed '1,/^import ui2$/d' "$root/desktop/tools/tests/battery_test.v" >> "$work/ui/settings_test.v"
printf "Module { name: 'settings_tests' }\n" > "$work/ui/v.mod"
for name in settings settings_search switcher settings_persistence clock_settings keyboard_layout power_session settings_power settings_sidebar pointer_speed renderer i18n; do
    "$v" -nocache -gc none -manualfree -enable-globals -stats -d ui2_headless \
        -path "@vlib|@vmodules|$work/modules|$root|$root/third_party|$root/tools/accounts" "$work/ui/${name}_test.v"
done
# Each area's translated text, beside i18n_test.v's checks that
# every language is complete.
for test in "$root"/desktop/tools/tests/i18n_*_test.v; do
    case "$test" in *_memory_test.v) continue ;; esac
    cp "$test" "$work/ui/"
    "$v" -nocache -gc none -manualfree -enable-globals -stats -d ui2_headless \
        -path "@vlib|@vmodules|$work/modules|$root|$root/third_party|$root/tools/accounts" "$work/ui/$(basename "$test")"
done
"$v" -nocache -gc none -manualfree -enable-globals -stats -d ui2_headless -d track_heap \
    -path "@vlib|@vmodules|$work/modules|$root|$root/third_party|$root/tools/accounts" "$work/ui/memory_test.v"

"$v" -nocache -cc clang -gc none -manualfree -enable-globals -stats -d ui2_headless -d track_heap \
    -path "@vlib|@vmodules|$work/modules|$root|$root/third_party|$root/tools/accounts" "$work/ui/settings_search_memory_test.v"

cp "$root/desktop/tools/tests/i18n_japanese_memory_test.v" "$work/ui/"
"$v" -nocache -cc clang -gc none -manualfree -enable-globals -stats -d ui2_headless -d track_heap \
    -path "@vlib|@vmodules|$work/modules|$root|$root/third_party|$root/tools/accounts" "$work/ui/i18n_japanese_memory_test.v"

# What the desktop does for power for as long as it runs keeps nothing.
cp "$root/desktop/tools/tests/power_memory_test.v" "$work/ui/"
cp "$root/desktop/tools/tests/renderer_memory_test.v" "$work/ui/"
"$v" -nocache -cc clang -gc none -manualfree -enable-globals -stats -d ui2_headless -d track_heap \
    -path "@vlib|@vmodules|$work/modules|$root|$root/third_party|$root/tools/accounts" "$work/ui/power_memory_test.v"

# Nor does a frame recorded for a GPU, or a look at the Graphics page.
"$v" -nocache -cc clang -gc none -manualfree -enable-globals -stats -d ui2_headless -d track_heap \
    -path "@vlib|@vmodules|$work/modules|$root|$root/third_party|$root/tools/accounts" "$work/ui/renderer_memory_test.v"
