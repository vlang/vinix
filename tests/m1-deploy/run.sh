#!/bin/bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/vinix-m1-deploy-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT
fixture="$work/fixture"
esp="$work/esp"

mkdir -p "$fixture/kernel/bin" "$fixture/build-support/init-aarch64" \
    "$fixture/boot-image/limine-bin" "$esp/boot"
mkdir -p "$fixture/scripts"
cp "$repo/scripts/deploy-m1-efi.sh" "$fixture/scripts/"

# A minimal ELF64/AArch64 header is enough for the deployment architecture
# guard and keeps this test independent of generated kernel artifacts.
"$repo/build-support/source-tools/run" m1-kernel "$fixture/kernel/bin/vinix"

export HOME="$work/home"
unset VINIX_FUSECODE_SOURCE

printf '%s\n' 'Limine 12.9.3 (aarch64, UEFI)' \
    > "$fixture/boot-image/limine-bin/BOOTAA64.EFI"
cp "$repo/build-support/limine.conf" "$fixture/build-support/limine.conf"
mkdir -p "$work/root/sbin"
printf '#!/bin/sh\n' > "$work/root/sbin/init"
image="$fixture/build-support/init-aarch64/initramfs-desktop.tar.gz"
printf '%s\n' old > "$esp/boot/initramfs.tar"

# Old compact images can still be on disk after a source update. Reject them
# before replacing any boot payload, including when checked on the build host.
tar --format=ustar -czf "$image" -C "$work/root" .
if "$fixture/scripts/deploy-m1-efi.sh" --desktop-initramfs "$esp" \
    >"$work/stale.log" 2>&1; then
    echo "deployment accepted a desktop without Codex CLI" >&2
    exit 1
fi
grep -Fq 'M1 desktop initramfs is missing /usr/bin/codex' "$work/stale.log"
grep -Fxq old "$esp/boot/initramfs.tar"
test ! -e "$esp/boot/vinix"
mkdir -p "$work/root/usr/bin" "$work/root/usr/lib/codex/bin"
printf '#!/bin/sh\n' > "$work/root/usr/bin/codex"
tar --format=ustar -czf "$image" -C "$work/root" .
if "$fixture/scripts/deploy-m1-efi.sh" --check-desktop-initramfs "$image" \
    >"$work/incomplete.log" 2>&1; then
    echo "deployment preflight accepted Codex without its runtime" >&2
    exit 1
fi
grep -Fq 'M1 desktop initramfs is missing /usr/lib/codex/bin/codex' "$work/incomplete.log"
cp "$work/root/usr/bin/codex" "$work/root/usr/lib/codex/bin/codex"
printf '{}\n' > "$work/root/usr/lib/codex/codex-package.json"
tar --format=ustar -cf "$work/initramfs-desktop.tar" -C "$work/root" .
gzip -n -6 -c "$work/initramfs-desktop.tar" > "$image"
"$fixture/scripts/deploy-m1-efi.sh" --check-desktop-initramfs "$image" > "$work/check.log"
grep -Fq 'M1 desktop initramfs includes Codex CLI' "$work/check.log"

# A packed desktop can come from a build that predates the native app,
# even with a current compositor or when Codex CLI is already there.
if VINIX_FUSECODE_SOURCE="$work/fusecode" \
    "$fixture/scripts/deploy-m1-efi.sh" --check-desktop-initramfs "$image" \
    >"$work/fusecode-missing.log" 2>&1; then
    echo "deployment preflight accepted an image without the expected FuseCode" >&2
    exit 1
fi
grep -Fq 'M1 desktop initramfs is missing /usr/bin/fusecode' "$work/fusecode-missing.log"
printf '#!/bin/sh\n' > "$work/root/usr/bin/fusecode"
cp "$work/root/usr/bin/fusecode" "$work/root/usr/bin/vinix-fusecode"
tar --format=ustar -czf "$work/obsolete.tar.gz" -C "$work/root" .
if "$fixture/scripts/deploy-m1-efi.sh" --check-desktop-initramfs "$work/obsolete.tar.gz" \
    >"$work/fusecode-obsolete.log" 2>&1; then
    echo "deployment preflight accepted the obsolete FuseCode launcher" >&2
    exit 1
fi
grep -Fq 'obsolete FuseCode launcher' "$work/fusecode-obsolete.log"
rm "$work/root/usr/bin/vinix-fusecode"
mkdir -p "$work/root/usr/bin/assets" "$work/root/usr/libexec/vinix-fusecode"
touch "$work/root/usr/bin/assets/fusecode.png"
tar --format=ustar -czf "$work/incomplete-fusecode.tar.gz" -C "$work/root" .
if "$fixture/scripts/deploy-m1-efi.sh" --check-desktop-initramfs "$work/incomplete-fusecode.tar.gz" \
    >"$work/fusecode-incomplete.log" 2>&1; then
    echo "deployment preflight accepted FuseCode without its native executable" >&2
    exit 1
fi
grep -Fq 'M1 desktop initramfs is missing /usr/libexec/vinix-fusecode/fusecode' "$work/fusecode-incomplete.log"
cp "$work/root/usr/bin/fusecode" "$work/root/usr/libexec/vinix-fusecode/fusecode"
revision=0123456789abcdef0123456789abcdef01234567
printf '%s\n' "$revision" > "$work/root/usr/libexec/vinix-fusecode/source-revision"
tar --format=ustar -cf "$work/initramfs-desktop.tar" -C "$work/root" .
gzip -n -6 -c "$work/initramfs-desktop.tar" > "$image"
"$fixture/scripts/deploy-m1-efi.sh" --check-desktop-initramfs "$image" >"$work/fusecode-check.log"
grep -Fq "M1 desktop initramfs includes native FuseCode $revision" "$work/fusecode-check.log"

# A direct/default kernel build omits the MP request. It must be rejected
# before the old single-core image can be copied to a real M1.
cp "$fixture/kernel/bin/vinix" "$work/vinix-with-mp"
dd if="$work/vinix-with-mp" of="$fixture/kernel/bin/vinix" bs=64 count=1 \
    2>/dev/null
if "$fixture/scripts/deploy-m1-efi.sh" --desktop-initramfs "$esp" \
    >"$work/single-core.log" 2>&1; then
    echo "deployment accepted an M1 kernel without the MP request" >&2
    exit 1
fi
grep -Fq 'M1 kernel has no Limine MP request' "$work/single-core.log"
cp "$work/vinix-with-mp" "$fixture/kernel/bin/vinix"

"$fixture/scripts/deploy-m1-efi.sh" --desktop-initramfs "$esp" >"$work/deploy.log"
grep -Fq 'native boot limit: 4 CPUs' "$work/deploy.log"
cmp -s "$fixture/build-support/init-aarch64/initramfs-desktop.tar.gz" \
    "$esp/boot/initramfs.tar"
grep -Fq 'module_path: $boot():/boot/initramfs.tar' \
    "$esp/EFI/BOOT/limine.conf"
gzip -cd "$esp/boot/initramfs.tar" | cmp -s - "$work/initramfs-desktop.tar"
if find "$esp" -name '*.vinix-new' -print | grep -q .; then
    echo "deployment left a staging file on the ESP" >&2
    exit 1
fi

# The default profile hands off an external GOP when present, and can start
# panel DCP. The DCP recovery entry also turns off automatic handoff.
conf="$esp/EFI/BOOT/limine.conf"
[ "$(grep '^/' "$conf" | tr '\n' '|')" = '/Vinix|/Vinix without Apple DCP|' ]
grep -Fxq 'timeout: 5' "$conf"
sed -n '/^\/Vinix$/,/^$/p' "$conf" | grep -Fxq '    cmdline: vinix.hang_dump=1 vinix.display=auto vinix.apple_dcp=1'
sed -n '/^\/Vinix without Apple DCP$/,$p' "$conf" > "$work/dcp-recovery"
grep -Fxq '    cmdline: vinix.hang_dump=1 vinix.apple_dcp=0' "$work/dcp-recovery"
grep -Fxq '    kernel_path: boot():/boot/vinix' "$work/dcp-recovery"
grep -Fxq '    module_path: $boot():/boot/initramfs.tar' "$work/dcp-recovery"
if grep -q '^[[:space:]]*resolution:' "$conf"; then
    echo 'DCP deployment requested a firmware framebuffer mode change' >&2
    exit 1
fi

# Each recovery entry disables just the named driver.
"$fixture/scripts/deploy-m1-efi.sh" --apple-wifi --no-apple-speakers --desktop-initramfs \
    "$esp" >"$work/wifi.log"
[ "$(grep '^/' "$conf" | tr '\n' '|')" = '/Vinix|/Vinix without Wi-Fi|/Vinix without Apple DCP|' ]
grep -Fxq 'timeout: 5' "$conf"
sed -n '/^\/Vinix$/,/^$/p' "$conf" | grep -Fxq '    cmdline: vinix.apple_wifi=1 vinix.serror=report vinix.apple_speakers=0 vinix.hang_dump=1 vinix.display=auto vinix.apple_dcp=1'
sed -n '/^\/Vinix without Wi-Fi$/,/^$/p' "$conf" >"$work/plain-entry"
grep -Fxq '    cmdline: vinix.serror=report vinix.apple_speakers=0 vinix.hang_dump=1 vinix.display=auto vinix.apple_dcp=1' "$work/plain-entry"
grep -Fxq '    kernel_path: boot():/boot/vinix' "$work/plain-entry"
grep -Fxq '    module_path: $boot():/boot/initramfs.tar' "$work/plain-entry"
sed -n '/^\/Vinix without Apple DCP$/,$p' "$conf" | grep -Fxq '    cmdline: vinix.apple_wifi=1 vinix.serror=report vinix.apple_speakers=0 vinix.hang_dump=1 vinix.apple_dcp=0'

# The built-in-panel profile starts DCP regardless of GOP dimensions and
# retains the recovery entry and the inherited mode.
"$fixture/scripts/deploy-m1-efi.sh" --desktop-initramfs --apple-dcp "$esp" > "$work/panel.log"
[ "$(grep '^/' "$conf" | tr '\n' '|')" = '/Vinix|/Vinix without Apple DCP|' ]
sed -n '/^\/Vinix$/,/^$/p' "$conf" | grep -Fxq '    cmdline: vinix.hang_dump=1 vinix.apple_dcp=1'
sed -n '/^\/Vinix without Apple DCP$/,$p' "$conf" | grep -Fxq '    cmdline: vinix.hang_dump=1 vinix.apple_dcp=0'
if grep -q '^[[:space:]]*resolution:' "$conf"; then
    echo 'built-in-panel deployment requested a firmware framebuffer mode change' >&2
    exit 1
fi

"$fixture/scripts/deploy-m1-efi.sh" --desktop-initramfs --apple-dcp --no-apple-dcp \
    "$esp" > "$work/dcp-off.log"
[ "$(grep '^/' "$conf")" = '/Vinix' ]
grep -Fxq 'timeout: 0' "$conf"
grep -Fxq '    cmdline: vinix.hang_dump=1 vinix.apple_dcp=0' "$conf"

# External handoff wins over an explicit DCP request, regardless of flag order.
"$fixture/scripts/deploy-m1-efi.sh" --desktop-initramfs --external-display --apple-dcp \
    "$esp" > "$work/studio.log"
[ "$(grep '^/' "$conf")" = '/Vinix' ]
grep -Fxq '    cmdline: vinix.hang_dump=1 vinix.display=external vinix.display_hotplug=1 vinix.display_coldplug=reboot vinix.apple_dcp=0' "$conf"

echo "PASS compressed M1 ESP deployment"
