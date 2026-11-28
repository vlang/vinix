#!/bin/bash
set -eu

repo="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/vinix-desktop-helper-test.XXXXXX")"
cleanup() {
	rm -rf "$work"
}
trap cleanup EXIT INT TERM

mkdir -p "$work/home/desktop" "$work/home/vmodules/ui2" \
	"$work/system/desktop" "$work/system/vmodules/ui2" "$work/bin"
printf 'module main\nfn main() {}\n' > "$work/home/desktop/main.v"
printf 'Module { name: "ui2" }\n' > "$work/home/vmodules/ui2/v.mod"
printf 'module main\nfn main() {}\n' > "$work/system/desktop/main.v"
printf 'void vinix_gpu_present_frame(void) {}\n' > "$work/system/desktop/gpu-present-soft.c"
printf 'Module { name: "ui2" }\n' > "$work/system/vmodules/ui2/v.mod"
printf '%s\n' old-generation > "$work/home/.vinix-desktop-dev-version"
printf '%s\n' current-generation > "$work/system/.source-version"

cat > "$work/bin/v" <<'EOF'
#!/bin/sh
if [ "${1:-}" = version ]; then
	echo 'V test'
	exit 0
fi
echo 'test compiler stdout should stay out of an interactive terminal'
echo 'test compiler stderr should stay out of an interactive terminal' >&2
printf '%s\n' "${VINIX_DESKTOP_TEST_CC_LINE:-  > cc -o out src.c}"
printf '%s\n' "$*" > "$VINIX_DESKTOP_TEST_V_ARGS"
if tcc -v >/dev/null 2>&1; then
	echo 'desktop build left the implicit TCC probe enabled' >&2
	exit 1
fi
printf '%s\n' "$V3CACHE" > "$VINIX_DESKTOP_TEST_CACHE_PATH"
printf '%s\n' "$(command -v cc)" > "$VINIX_DESKTOP_TEST_CC_PATH"
printf '%s\n' "${VFLAGS-unset}" > "$VINIX_DESKTOP_TEST_VFLAGS"
cc "-B$VINIX_DESKTOP_VROOT/thirdparty/tcc/lib" \
	"-I$VINIX_DESKTOP_VROOT/thirdparty/tcc/lib/include" \
	"-L$VINIX_DESKTOP_VROOT/thirdparty/tcc/lib" -I/usr/include
output=
last=
while [ "$#" -gt 0 ]; do
	if [ "$1" = -o ]; then
		output=$2
		shift
	else
		last=$1
	fi
	shift
done
[ -n "$output" ] || exit 1
printf 'int main(void) { return 0; }\n' > "$output.stage"
mv -f "$output.stage" "$output"
if [ -n "${VINIX_DESKTOP_TEST_STAGED_SOURCE:-}" ]; then
	cp "$last/main.v" "$VINIX_DESKTOP_TEST_STAGED_SOURCE"
fi
EOF
cat > "$work/bin/tcc" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" > "$VINIX_DESKTOP_TEST_TCC_ARGS"
if [ "${1:-}" = -c ]; then
	shift
	[ "$1" = -o ] || exit 1
	printf 'test compatibility object\n' > "$2"
fi
EOF
cat > "$work/bin/python3" <<'EOF'
#!/bin/sh
echo 'guest Python must not be used for host-source staging' >&2
exit 1
EOF
cat > "$work/bin/vinix-host-sync" <<'EOF'
#!/bin/sh
: > "$VINIX_DESKTOP_TEST_SYNCED"
EOF
chmod 755 "$work/bin/v" "$work/bin/tcc" "$work/bin/python3"
chmod 755 "$work/bin/vinix-host-sync"

output="$(
	PATH="$work/bin:/usr/bin:/bin" \
	VINIX_DESKTOP_HOME_DEV="$work/home" \
	VINIX_DESKTOP_SYSTEM_DEV="$work/system" \
	VINIX_DESKTOP_OUTPUT="$work/vinix-desktop" \
	VINIX_DESKTOP_V_COMPILER="$work/bin/v" \
	VINIX_DESKTOP_V3CACHE="$work/v3" \
	VINIX_DESKTOP_TEST_CACHE_PATH="$work/cache-path" \
	VINIX_DESKTOP_TEST_CC_PATH="$work/cc-path" \
	VINIX_DESKTOP_TEST_VFLAGS="$work/vflags" \
	VINIX_DESKTOP_TEST_TCC_ARGS="$work/tcc-args" \
	VINIX_DESKTOP_TEST_V_ARGS="$work/v-args" \
		"$repo/build-support/vinix-desktop-build" --no-reload 2>&1
)"
case "$output" in
	*"editable desktop tree is from another image; using the system source copy"*) ;;
	*) echo "desktop helper did not reject its stale editable tree" >&2; exit 1 ;;
esac
case "$output" in
	*'test compiler stdout'*|*'test compiler stderr'*)
		echo "desktop helper leaked successful compiler chatter" >&2
		exit 1
		;;
esac
grep -F "$work/system/desktop" "$work/v-args" >/dev/null
grep -F "$work/system/vmodules" "$work/v-args" >/dev/null
grep -F -- "-o $work/home/.cache/vinix-desktop/build/vinix-desktop" "$work/v-args" >/dev/null
[ -x "$work/vinix-desktop" ]
[ "$work/vinix-desktop" -ef "$work/home/.cache/vinix-desktop/build/vinix-desktop" ]
grep -Fqx "$work/v3" "$work/cache-path"
grep -Fqx '' "$work/vflags"
grep -Fqx "$work/home/.cache/vinix-desktop/bin/cc" "$work/cc-path"
grep -Fqx -- '-I/usr/include' "$work/tcc-args"
[ -f "$work/home/.cache/vinix-desktop/compat/time-autostr.o" ]
[ -f "$work/home/.cache/vinix-desktop/compat/gpu-present-soft.o" ]
grep -F -- "$work/home/.cache/vinix-desktop/compat/gpu-present-soft.o" "$work/v-args" >/dev/null
grep -F -- "$work/home/.cache/vinix-desktop/compat/time-autostr.o" "$work/v-args" >/dev/null
ln "$work/home/.cache/vinix-desktop/bin/cc" "$work/first-cc-shim"
ln "$work/home/.cache/vinix-desktop/bin/tcc" "$work/first-tcc-shim"
ln "$work/home/.cache/vinix-desktop/compat/time-autostr.o" "$work/first-compat-object"

cp "$work/system/.source-version" "$work/home/.vinix-desktop-dev-version"
PATH="$work/bin:/usr/bin:/bin" \
VINIX_DESKTOP_HOME_DEV="$work/home" \
VINIX_DESKTOP_SYSTEM_DEV="$work/system" \
VINIX_DESKTOP_OUTPUT="$work/vinix-desktop" \
VINIX_DESKTOP_V_COMPILER="$work/bin/v" \
VINIX_DESKTOP_V3CACHE="$work/v3" \
VINIX_DESKTOP_TEST_CACHE_PATH="$work/cache-path" \
VINIX_DESKTOP_TEST_CC_PATH="$work/cc-path" \
VINIX_DESKTOP_TEST_VFLAGS="$work/vflags" \
VINIX_DESKTOP_TEST_TCC_ARGS="$work/tcc-args" \
VINIX_DESKTOP_TEST_V_ARGS="$work/v-args" \
	"$repo/build-support/vinix-desktop-build" --no-reload >/dev/null
grep -F "$work/home/desktop" "$work/v-args" >/dev/null
grep -F "$work/home/vmodules" "$work/v-args" >/dev/null
[ "$work/first-cc-shim" -ef "$work/home/.cache/vinix-desktop/bin/cc" ]
[ "$work/first-tcc-shim" -ef "$work/home/.cache/vinix-desktop/bin/tcc" ]
[ "$work/first-compat-object" -ef "$work/home/.cache/vinix-desktop/compat/time-autostr.o" ]

# A QEMU host share takes precedence over the image-seeded copies. Staging is
# performed by the macOS source service, so the guest helper must consume the
# materialized trees without invoking Python.
host="$work/host"
mkdir -p "$host/desktop" "$host/.vinix-build/desktop" \
	"$host/.vinix-build/vmodules/ui2" "$host/third_party/ui2"
cat > "$host/desktop/main.v" <<'EOF'
// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main
fn main() {}
EOF
cat > "$host/.vinix-build/desktop/main.v" <<'EOF'
// SPDX-License-Identifier: GPL-2.0-or-later
module main
fn main() {}
EOF
printf 'Module { name: "ui2" }\n' > "$host/.vinix-build/vmodules/ui2/v.mod"
printf 'host service\n' > "$work/host-source-url"
PATH="$work/bin:/usr/bin:/bin" \
VINIX_HOST_SOURCE_URL_FILE="$work/host-source-url" \
VINIX_HOST_MOUNT="$host" \
VINIX_DESKTOP_HOME_DEV="$work/home" \
VINIX_DESKTOP_SYSTEM_DEV="$work/system" \
VINIX_DESKTOP_OUTPUT="$work/vinix-desktop" \
VINIX_DESKTOP_V_COMPILER="$work/bin/v" \
VINIX_DESKTOP_V3CACHE="$work/v3" \
VINIX_DESKTOP_TEST_CACHE_PATH="$work/cache-path" \
VINIX_DESKTOP_TEST_CC_PATH="$work/cc-path" \
VINIX_DESKTOP_TEST_VFLAGS="$work/vflags" \
VINIX_DESKTOP_TEST_TCC_ARGS="$work/tcc-args" \
VINIX_DESKTOP_TEST_SYNCED="$work/synced" \
VINIX_DESKTOP_TEST_V_ARGS="$work/v-args" \
VINIX_DESKTOP_TEST_STAGED_SOURCE="$work/staged-main.v" \
	"$repo/build-support/vinix-desktop-build" --no-reload >/dev/null
test -f "$work/synced"
grep -F "$host|$host/third_party" "$work/v-args" >/dev/null
if grep -Fq -- '-cc' "$work/v-args"; then
	echo "desktop build disabled V3 module caching with an explicit C compiler" >&2
	exit 1
fi
if grep -Fq -- '-new-compiler' "$work/v-args"; then
	echo "desktop build passed -new-compiler, which current V rejects" >&2
	exit 1
fi
grep -F -- '-no-retry-compilation' "$work/v-args" >/dev/null
grep -F -- '-showcc' "$work/v-args" >/dev/null
grep -F -- "-exclude @vlib/time/timer*.c.v,@vlib/sync/waitgroup*.c.v" "$work/v-args" >/dev/null
grep -F -- '-cflags -I/usr/include' "$work/v-args" >/dev/null
grep -F -- '-ldflags -static' "$work/v-args" >/dev/null
grep -F '/desktop' "$work/v-args" >/dev/null
if grep -Fq -- '-d glibc' "$work/v-args"; then
	echo "desktop build selected glibc for its musl/TCC output" >&2
	exit 1
fi
if grep -Fq -- '-prod' "$work/v-args"; then
	echo "desktop build unexpectedly selected production compilation" >&2
	exit 1
fi
grep -Fqx '// SPDX-License-Identifier: GPL-2.0-or-later' "$work/staged-main.v"
if grep -Fq 'All rights reserved.' "$work/staged-main.v"; then
	echo "desktop build retained the V3-incompatible redundant preamble" >&2
	exit 1
fi

# A successful V exit is insufficient if its C driver silently chose another
# compiler. The helper must keep the current binary when that happens.
printf 'existing desktop\n' > "$work/vinix-desktop"
if PATH="$work/bin:/usr/bin:/bin" \
	VINIX_DESKTOP_HOME_DEV="$work/home" \
	VINIX_DESKTOP_SYSTEM_DEV="$work/system" \
	VINIX_DESKTOP_OUTPUT="$work/vinix-desktop" \
	VINIX_DESKTOP_V_COMPILER="$work/bin/v" \
	VINIX_DESKTOP_V3CACHE="$work/v3" \
	VINIX_DESKTOP_TEST_CACHE_PATH="$work/cache-path" \
	VINIX_DESKTOP_TEST_CC_PATH="$work/cc-path" \
	VINIX_DESKTOP_TEST_VFLAGS="$work/vflags" \
	VINIX_DESKTOP_TEST_TCC_ARGS="$work/tcc-args" \
	VINIX_DESKTOP_TEST_V_ARGS="$work/v-args" \
	VINIX_DESKTOP_TEST_CC_LINE='  > gcc -o out src.c' \
	"$repo/build-support/vinix-desktop-build" --no-reload >/dev/null 2>&1; then
	echo "desktop helper accepted a build without TCC" >&2
	exit 1
fi
grep -Fqx 'existing desktop' "$work/vinix-desktop"

# The old Terminal is torn down on reload. Pass its monotonic start time to
# the reload helper so the replacement Terminal can report the full duration.
cat > "$work/bin/vinix-desktop-reload" <<'EOF'
#!/bin/sh
printf '%s\n' "$VINIX_DESKTOP_REBUILD_STARTED" > "$VINIX_DESKTOP_TEST_STARTED"
printf '%s\n' "$VINIX_DESKTOP_REBUILD_SHELL" > "$VINIX_DESKTOP_TEST_SHELL"
printf '%s\n' "$1" > "$VINIX_DESKTOP_TEST_RELOAD_OUTPUT"
EOF
chmod 755 "$work/bin/vinix-desktop-reload"
printf '1000.00 1000.00\n' > "$work/uptime"
PATH="$work/bin:/usr/bin:/bin" \
VINIX_DESKTOP_UPTIME_FILE="$work/uptime" \
VINIX_HOST_SOURCE_URL_FILE="$work/no-host-source" \
VINIX_DESKTOP_HOME_DEV="$work/home" \
VINIX_DESKTOP_SYSTEM_DEV="$work/system" \
VINIX_DESKTOP_OUTPUT="$work/vinix-desktop" \
VINIX_DESKTOP_V_COMPILER="$work/bin/v" \
VINIX_DESKTOP_V3CACHE="$work/v3" \
VINIX_DESKTOP_TEST_CACHE_PATH="$work/cache-path" \
VINIX_DESKTOP_TEST_CC_PATH="$work/cc-path" \
VINIX_DESKTOP_TEST_VFLAGS="$work/vflags" \
VINIX_DESKTOP_TEST_TCC_ARGS="$work/tcc-args" \
VINIX_DESKTOP_TEST_V_ARGS="$work/v-args" \
VINIX_DESKTOP_TEST_STARTED="$work/rebuild-started" \
VINIX_DESKTOP_TEST_SHELL="$work/rebuild-shell" \
VINIX_DESKTOP_TEST_RELOAD_OUTPUT="$work/reload-output" \
	"$repo/build-support/vinix-desktop-build" >/dev/null
grep -Fqx '1000.00' "$work/rebuild-started"
grep -Eq '^[1-9][0-9]*$' "$work/rebuild-shell"
grep -Fqx "$work/vinix-desktop" "$work/reload-output"

echo "PASS desktop build helper source selection and host staging"
