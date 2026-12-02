#!/bin/bash
# Deploy Vinix ARM64 boot files to an already-mounted EFI System Partition.
# Usage: ./scripts/deploy-m1-efi.sh [--apple-studio-display] [--desktop-initramfs] /path/to/mounted/esp
# Check a desktop payload without mounting an ESP: --check-desktop-initramfs IMAGE

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

check_desktop_initramfs() {
    local image="$1" contents path revision digest expected
    local vox_runtime=usr/libexec/vinix-vox/root
    if [ ! -f "$image" ]; then
        echo "error: compressed desktop initramfs not built: $image" >&2
        echo "hint: run ./scripts/build-desktop-aarch64.sh --compact-initramfs --with-asahi-gpu" >&2
        return 1
    fi
    if ! gzip -t "$image" || ! contents="$(tar -tf "$image" | sed 's#^\./##')"; then
        echo "error: compressed desktop initramfs is corrupt: $image" >&2
        return 1
    fi
    if grep -Fxq 'usr/bin/vinix-fusecode' <<< "$contents"; then
        echo "error: M1 desktop initramfs still contains the obsolete FuseCode launcher: $image" >&2
        return 1
    fi
    if ! grep -Fxq 'usr/bin/witty' <<< "$contents"; then
        echo "error: M1 desktop initramfs is missing /usr/bin/witty: $image" >&2
        return 1
    fi
    for path in usr/bin/codex usr/lib/codex/bin/codex usr/lib/codex/codex-package.json; do
        if ! grep -Fxq "$path" <<< "$contents"; then
            echo "error: M1 desktop initramfs is missing /$path: $image" >&2
            echo "hint: rebuild the compact desktop image before deploying" >&2
            return 1
        fi
    done
    echo "M1 desktop initramfs includes Codex CLI"
    if [ -n "${VINIX_FUSECODE_SOURCE:-}" ] ||
       [ -f "$SCRIPT_DIR/../fusecode/ui2_app.v" ] ||
       [ -f "${HOME:-}/code/fusecode/ui2_app.v" ] ||
       grep -Eq '^usr/(bin/(fusecode|assets/fusecode\.png)$|libexec/vinix-fusecode(/|$))' <<< "$contents"; then
        for path in usr/bin/fusecode usr/bin/assets/fusecode.png \
            usr/libexec/vinix-fusecode/fusecode usr/libexec/vinix-fusecode/source-revision; do
            if ! grep -Fxq "$path" <<< "$contents"; then
                echo "error: M1 desktop initramfs is missing /$path: $image" >&2
                return 1
            fi
        done
        path=usr/libexec/vinix-fusecode/source-revision
        revision="$(tar -xOf "$image" "./$path" 2>/dev/null || tar -xOf "$image" "$path")"
        if ! [[ "$revision" =~ ^[0-9a-f]{40}$ ]]; then
            echo "error: invalid FuseCode source revision in $image" >&2
            return 1
        fi
        echo "M1 desktop initramfs includes native FuseCode $revision"
    fi
    for path in usr/bin/vox "$vox_runtime/usr/bin/vox" "$vox_runtime/lib/ld-musl-aarch64.so.1" \
        "$vox_runtime/usr/share/fonts/vinix/Roboto-Regular.ttf" "$vox_runtime/etc/fonts/vox.conf" \
        "$vox_runtime/etc/ssl/certs/ca-certificates.crt" \
        usr/libexec/vinix-vox/source-revision usr/libexec/vinix-vox/browser-sha256; do
        if ! grep -Fxq "$path" <<< "$contents"; then
            echo "error: M1 desktop initramfs is missing /$path: $image" >&2
            return 1
        fi
    done
    path=usr/libexec/vinix-vox/source-revision
    revision="$(tar -xOf "$image" "./$path" 2>/dev/null || tar -xOf "$image" "$path")"
    if ! [[ "$revision" =~ ^[0-9a-f]{40}$ ]]; then
        echo "error: invalid Vox source revision in $image" >&2
        return 1
    fi
    path=usr/libexec/vinix-vox/browser-sha256
    digest="$(tar -xOf "$image" "./$path" 2>/dev/null || tar -xOf "$image" "$path")"
    if ! [[ "$digest" =~ ^[0-9a-f]{64}$ ]]; then
        echo "error: invalid Vox browser checksum in $image" >&2
        return 1
    fi
    local vox_package="${VINIX_VOX_ARM64_STAGING:-${HOME:-}/.local/state/vinix-vox/preinstall}"
    if [ -f "$vox_package/$path" ]; then
        expected="$(cat "$vox_package/$path")"
        if [ "$digest" != "$expected" ]; then
            echo "error: M1 desktop initramfs has Vox build $digest, expected $expected" >&2
            return 1
        fi
    fi
    echo "M1 desktop initramfs includes Vox $revision (${digest:0:12})"
}

if [ "${1:-}" = --check-desktop-initramfs ]; then
    if [ "$#" -ne 2 ]; then
        echo "usage: $0 --check-desktop-initramfs <initramfs-desktop.tar.gz>" >&2
        exit 2
    fi
    check_desktop_initramfs "$2"
    exit
fi

ESP_MOUNT=""
ENABLE_APPLE_GPU=0
APPLE_DCP=""
USE_INTERNAL_DISPLAY=0
GPU_PROBE_ONLY=0
USE_MINIMAL_INITRAMFS=0
USE_SOUND_INITRAMFS=0
REQUIRE_APPLE_SPEAKERS=0
USE_DESKTOP_INITRAMFS=0
INITRAMFS_COMPRESSED=0
USE_NATIVE_RESOLUTION=0
USE_EXTERNAL_DISPLAY=0
CMDLINE_EXTRA=""

for argument in "$@"; do
    case "$argument" in
        --apple-gpu)
            ENABLE_APPLE_GPU=1
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.apple_gpu=1"
            ;;
        --gpu-probe-only)
            # Allow a deliberately kernel-only AGX probe. Normal GPU deploys
            # fail if Mesa or the hardware smoke test is absent, because such
            # an image cannot answer whether acceleration works.
            GPU_PROBE_ONLY=1
            ;;
        --apple-dcp)
            APPLE_DCP=1
            USE_INTERNAL_DISPLAY=1
            ;;
        --no-apple-dcp)
            APPLE_DCP=0
            USE_INTERNAL_DISPLAY=0
            ;;
        --apple-battery)
            # Explicitly enable the read-only SMC battery client (it is also
            # the safe ARM64 default) behind /dev/battery.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.apple_battery=1"
            ;;
        --apple-wifi)
            # The BCM4378 probe and /dev/wlan0 are deliberately opt-in because
            # the driver takes over PCIe/DART state left by the bootloader.
            # An access the M1 refuses arrives as an SError, some time after it.
            # While this driver is being brought up it is reported, not fatal.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.apple_wifi=1 vinix.serror=report"
            ;;
        --apple-ans)
            # ANS2 storage: discovery, namespace reads and validated GPT views.
            # Read-only on its own -- writing needs --ans-rw to name a target.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.apple_ans=1"
            ;;
        --ans-rw=*)
            # Authorises writes to exactly one Linux-data GPT partition, by
            # PARTUUID. Nothing else on the disk becomes writable, which is the
            # whole of what makes this safe to boot on a machine that still has
            # macOS on it. There is no default and there must not be one.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.apple_ans=1 vinix.ans_rw=PARTUUID=${argument#*=}"
            ;;
        --ans-persist=*)
            # Mount one ext2 partition, by PARTUUID, read-write over /root:
            # the desktop's users and files survive a reboot. Vinix refuses
            # a volume an unclean shutdown left dirty, so scripts/kek.sh checks it
            # from macOS before each deployment.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.apple_ans=1 vinix.persist=PARTUUID=${argument#*=}"
            ;;
        --ans-root=*)
            # Boot root from that partition instead of the initramfs, read-only.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.apple_ans=1 vinix.root=PARTUUID=${argument#*=} vinix.rootfstype=ext2 vinix.rootmode=ro vinix.rootfallback=initramfs"
            ;;
        --all-drivers)
            # Enable every optional Apple subsystem in one switch. Battery is
            # already the safe default but remains explicit in this mode.
            ENABLE_APPLE_GPU=1
            APPLE_DCP=1
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.apple_gpu=1 vinix.apple_battery=1 vinix.apple_wifi=1"
            ;;
        --native-resolution)
            # Drop the resolution request so Limine keeps whatever mode the
            # firmware already set. Apple Silicon's display is a fixed
            # framebuffer m1n1 programmed; U-Boot's GOP exposes essentially
            # that one mode, and asking for another blanks the panel at the
            # very moment Limine applies it, just before entering the kernel.
            USE_NATIVE_RESOLUTION=1
            ;;
        --apple-studio-display|--external-display)
            # Preserve the GOP scanout selected by iBoot/m1n1 and ask Vinix
            # to choose the largest output if firmware exposes more than one.
            # The native internal-panel DCP probe must stay off: it owns a
            # different connector and can reset the shared display fabric.
            USE_EXTERNAL_DISPLAY=1
            USE_NATIVE_RESOLUTION=1
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.display=external vinix.display_hotplug=1 vinix.display_coldplug=reboot"
            ;;
        --apple-display-hotplug)
            # Monitor both CD321x Type-C controllers. This is useful when
            # testing reconnect independently of GOP selection; it does not
            # enable the first-attach reboot policy.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.display_hotplug=1"
            ;;
        --force-fault)
            # Self-test of the signal channel: fault on purpose and expect a
            # reboot. If the machine does not reboot, PSCI reset is missing
            # and a quiet machine proves nothing about the kernel.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.force_fault=1"
            ;;
        --halt-at=*)
            # Power off once boot reaches this stage. On a machine with no
            # console and no usable framebuffer, "did it power off?" is the
            # only observable bit, so this turns each stage into a yes/no test.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.halt_at=${argument#*=}"
            ;;
        --no-early-term)
            # Skip flanterm entirely. Its init clears the framebuffer, so a
            # hang at or just after it looks identical to a kernel that never
            # ran. Without it the stage bars survive and the bar count is the
            # last stage reached.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.no_early_term=1"
            ;;
        --desktop-initramfs)
            # Boot into the full userland image with desktop-init and
            # vinix-desktop overlaid by scripts/build-desktop-aarch64.sh.
            USE_DESKTOP_INITRAMFS=1
            # A desktop that never draws gets the kernel's task dump on the
            # console a minute after init starts: there is no serial port.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.hang_dump=1"
            ;;
        --minimal-initramfs)
            # Boot with a few-KB initramfs instead of the 120 MB busybox one.
            # If a hang at Limine's "Loading module" line clears with this, the
            # problem is reading the large module, not the kernel.
            USE_MINIMAL_INITRAMFS=1
            ;;
        --sound-initramfs)
            USE_SOUND_INITRAMFS=1
            REQUIRE_APPLE_SPEAKERS=1
            ;;
        --apple-speakers)
            # Refuse a kernel without the M1 Air speaker driver. The driver
            # itself is on by default; this only checks that it was built in.
            REQUIRE_APPLE_SPEAKERS=1
            ;;
        --no-apple-speakers)
            # Leave the built-in speakers off: no /dev/dsp on this boot.
            CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.apple_speakers=0"
            ;;
        --help|-h)
            echo "usage: $0 [--apple-studio-display|--external-display] [--apple-display-hotplug] [--apple-gpu] [--gpu-probe-only] [--apple-dcp|--no-apple-dcp] [--apple-battery] [--apple-wifi] [--apple-ans] [--ans-rw=UUID] [--ans-persist=UUID] [--ans-root=UUID] [--all-drivers] [--minimal-initramfs] [--sound-initramfs] [--apple-speakers] [--no-apple-speakers] [--desktop-initramfs] [--no-early-term] [--halt-at=N] [--native-resolution] [--force-fault] <mounted_esp_path>"
            echo "       $0 --check-desktop-initramfs <initramfs-desktop.tar.gz>"
            exit 0
            ;;
        --*)
            echo "error: unknown option: $argument" >&2
            exit 1
            ;;
        *)
            if [ -n "$ESP_MOUNT" ]; then
                echo "error: multiple ESP paths supplied" >&2
                exit 1
            fi
            ESP_MOUNT="$argument"
            ;;
    esac
done

if [ -z "$ESP_MOUNT" ]; then
    echo "usage: $0 [--apple-studio-display|--external-display] [--apple-display-hotplug] [options] <mounted_esp_path>"
    exit 1
fi

if [ "$GPU_PROBE_ONLY" -eq 1 ] && [ "$ENABLE_APPLE_GPU" -ne 1 ]; then
    echo "error: --gpu-probe-only requires --apple-gpu or --all-drivers" >&2
    exit 1
fi
if [ "$USE_SOUND_INITRAMFS" -eq 1 ] && { [ "$USE_MINIMAL_INITRAMFS" -eq 1 ] || [ "$USE_DESKTOP_INITRAMFS" -eq 1 ]; }; then
    echo "error: --sound-initramfs cannot be combined with another initramfs mode" >&2
    exit 1
fi

if [ ! -d "$ESP_MOUNT" ]; then
    echo "error: ESP mount path does not exist: $ESP_MOUNT"
    exit 1
fi

# The t8103 DCP backlight uses the built-in panel and inherits firmware scanout.
# External-display handoff always takes priority over a request to start DCP.
if [ "$USE_EXTERNAL_DISPLAY" -eq 1 ]; then
    APPLE_DCP=0
elif [ "$USE_DESKTOP_INITRAMFS" -eq 1 ] && [ -z "$APPLE_DCP" ]; then
    APPLE_DCP=1
fi
# An explicit panel probe uses firmware's primary output. Automatic output
# selection can suppress DCP when the inherited GOP uses a different mode.
if [ "$USE_DESKTOP_INITRAMFS" -eq 1 ] && [ "$APPLE_DCP" = 1 ] &&
   [ "$USE_INTERNAL_DISPLAY" -eq 0 ]; then
    CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.display=auto"
fi
if [ -n "$APPLE_DCP" ]; then
    CMDLINE_EXTRA="$CMDLINE_EXTRA vinix.apple_dcp=$APPLE_DCP"
fi
if [ "$APPLE_DCP" = 1 ]; then
    USE_NATIVE_RESOLUTION=1
fi

KERNEL="$SCRIPT_DIR/kernel/bin/vinix"
INITRAMFS="$SCRIPT_DIR/build-support/init-aarch64/initramfs.tar"
MINIMAL_INITRAMFS="$SCRIPT_DIR/build-support/init-aarch64/initramfs-minimal.tar"
SOUND_INITRAMFS="$SCRIPT_DIR/build-support/init-aarch64/initramfs-sound.tar"
DESKTOP_INITRAMFS="$SCRIPT_DIR/build-support/init-aarch64/initramfs-desktop.tar"
DESKTOP_INITRAMFS_GZ="$DESKTOP_INITRAMFS.gz"
LIMINE_VERSION="12.9.3"
LIMINE_EFI_BIN="$SCRIPT_DIR/boot-image/limine-bin/BOOTAA64.EFI"
LIMINE_CONF="$SCRIPT_DIR/build-support/limine.conf"
LIMINE_EFI="$LIMINE_EFI_BIN"

if [ "$USE_DESKTOP_INITRAMFS" -eq 1 ]; then
    check_desktop_initramfs "$DESKTOP_INITRAMFS_GZ"
    INITRAMFS="$DESKTOP_INITRAMFS_GZ"
    INITRAMFS_COMPRESSED=1
    echo "using compressed desktop initramfs ($(wc -c < "$INITRAMFS" | tr -d ' ') bytes on ESP)"
fi
if [ "$USE_MINIMAL_INITRAMFS" -eq 1 ]; then
    if [ ! -f "$MINIMAL_INITRAMFS" ]; then
        echo "error: minimal initramfs not built: $MINIMAL_INITRAMFS" >&2
        exit 1
    fi
    INITRAMFS="$MINIMAL_INITRAMFS"
    echo "using minimal initramfs ($(wc -c < "$INITRAMFS" | tr -d ' ') bytes)"
fi
if [ "$USE_SOUND_INITRAMFS" -eq 1 ]; then
    if [ ! -f "$SOUND_INITRAMFS" ]; then
        echo "error: sound test initramfs not built: $SOUND_INITRAMFS" >&2
        echo "hint: run tests/apple-speakers/build-guest.sh" >&2
        exit 1
    fi
    INITRAMFS="$SOUND_INITRAMFS"
    echo "using sound test initramfs ($(wc -c < "$INITRAMFS" | tr -d ' ') bytes)"
fi

for f in "$KERNEL" "$INITRAMFS" "$LIMINE_EFI" "$LIMINE_CONF"; do
    if [ ! -f "$f" ]; then
        echo "error: missing required file: $f"
        exit 1
    fi
done

# Starting Apple APs is safe only through the VHE-aware Limine 12.8 path, and
# the native kernel now deliberately uses four CPUs. Refuse a stale single-core
# kernel even if every other deployment input is current.
SMP_REQUEST_ID=$'\x88\x8b\x4c\xdf\x30\xdd\xb1\xc7\x7b\xf0\x94\xa1\x83\xe8\x82\x0a\x7e\x85\x1b\x9a\x81\x7b\xa6\x95\xe0\x73\x6a\x3b\x72\x1b\xb6\xa0'
if ! LC_ALL=C grep -aFq "$SMP_REQUEST_ID" "$KERNEL"; then
    echo "error: M1 kernel has no Limine MP request" >&2
    echo "hint: rebuild with: make -C kernel ARCH=aarch64 CC=clang LIMINE_MP=1" >&2
    exit 1
fi
echo "kernel includes Limine MP request (native boot limit: 4 CPUs)"

# A kernel built from a tree that never calls speakers.initialise() boots
# normally and leaves no /dev/dsp. The speaker test then reads as a driver
# failure with no apple-speakers line on screen, when the driver never ran.
if [ "$REQUIRE_APPLE_SPEAKERS" -eq 1 ]; then
    if ! LC_ALL=C grep -aFq "apple-speakers: MacBook Air J313 speakers" "$KERNEL"; then
        echo "error: this kernel has no M1 Air speaker driver: $KERNEL" >&2
        echo "hint: rebuild it from a tree whose kernel/main_arm64.v calls speakers.initialise()" >&2
        exit 1
    fi
    echo "kernel includes the M1 Air speaker driver"
fi

if [ "$ENABLE_APPLE_GPU" -eq 1 ]; then
    echo "APPLE GPU: kernel AGX probe enabled"
    if [ "$GPU_PROBE_ONLY" -eq 1 ]; then
        echo "APPLE GPU: probe-only override selected; userspace acceleration is not required"
    else
        # A checkout compares the image's triangle with its V source, which
        # needs V. A deploy bundle (deploy-to-m1.sh) carries the C generated
        # from that source instead, so the M1 needs no compiler.
        triangle_source="$SCRIPT_DIR/gl-triangle/eglcore/core.v"
        if [ ! -f "$triangle_source" ] && [ -f "$SCRIPT_DIR/gl-triangle/egl_triangle.c" ]; then
            triangle_source="$SCRIPT_DIR/gl-triangle/egl_triangle.c"
        fi
        gpu_check=("$SCRIPT_DIR/build-support/check-m1-gpu-image.sh" \
            --kernel "$KERNEL" \
            --triangle-source "$triangle_source")
        if [ "$USE_DESKTOP_INITRAMFS" -eq 1 ]; then
            gpu_check+=(--desktop)
        fi
        if ! "${gpu_check[@]}" "$INITRAMFS"; then
            echo "error: refusing to deploy an M1 GPU image that cannot run the hardware test" >&2
            echo "hint: rebuild build-aarch64-asahi/staging in the ARM64 VM, then rebuild the selected image" >&2
            echo "hint: use --gpu-probe-only only when deliberately testing kernel probe/RTKit without Mesa" >&2
            exit 1
        fi
    fi
fi

echo "using limine EFI: $LIMINE_EFI"

# Limine 12.x contains the upstream VHE-aware Apple Silicon hand-off. Reject a
# stale loader and the unpatched build that requires protocol base revision 6.
if ! LC_ALL=C grep -aF "Limine ${LIMINE_VERSION} (aarch64, UEFI)" \
    "$LIMINE_EFI" >/dev/null \
    || LC_ALL=C grep -aF "Base revision %u is no longer supported for aarch64" \
        "$LIMINE_EFI" >/dev/null; then
    echo "error: $LIMINE_EFI is not the Vinix-compatible Limine ${LIMINE_VERSION} build" >&2
    echo "hint: run ./scripts/build-limine-aarch64.sh first" >&2
    exit 1
fi
echo "limine EFI is ${LIMINE_VERSION} with Apple VHE and Vinix base revision 2 support (sha256 $(shasum -a 256 "$LIMINE_EFI" | cut -c1-16))"

RUNTIME_CONF="$(mktemp "${TMPDIR:-/tmp}/vinix-limine.XXXXXX")"
cleanup() {
    rm -f "$RUNTIME_CONF" "$RUNTIME_CONF.next"
    rm -f "$ESP_MOUNT/EFI/BOOT/BOOTAA64.EFI.vinix-new" \
        "$ESP_MOUNT/boot/vinix.vinix-new" \
        "$ESP_MOUNT/boot/initramfs.tar.vinix-new" \
        "$ESP_MOUNT/boot/limine.conf.vinix-new" \
        "$ESP_MOUNT/limine.conf.vinix-new" \
        "$ESP_MOUNT/limine/limine.conf.vinix-new" \
        "$ESP_MOUNT/EFI/BOOT/limine.conf.vinix-new"
}
trap cleanup EXIT
CMDLINE_EXTRA="${CMDLINE_EXTRA# }"
if [ -n "$CMDLINE_EXTRA" ]; then
    awk -v extra="$CMDLINE_EXTRA" '
        /^[[:space:]]*cmdline:/ { found = 1; $0 = $0 " " extra }
        { print }
        END { if (!found) print "    cmdline: " extra }
    ' "$LIMINE_CONF" > "$RUNTIME_CONF"
    echo "kernel cmdline additions: $CMDLINE_EXTRA"
else
    cp "$LIMINE_CONF" "$RUNTIME_CONF"
fi

# Limine, not the kernel, expands the compact gzip module. Keep its on-disk
# name stable so existing verification and recovery tooling still has one
# canonical payload path.
if [ "$INITRAMFS_COMPRESSED" -eq 1 ]; then
    RUNTIME_CONF_NEXT="$RUNTIME_CONF.next"
    awk '
        /^[[:space:]]*module_path:/ && !replaced {
            print "    module_path: $boot():/boot/initramfs.tar"
            replaced = 1
            next
        }
        { print }
        END {
            if (!replaced) print "    module_path: $boot():/boot/initramfs.tar"
        }
    ' "$RUNTIME_CONF" > "$RUNTIME_CONF_NEXT"
    mv -f "$RUNTIME_CONF_NEXT" "$RUNTIME_CONF"
fi

KERNEL_FILE_INFO="$(file -b "$KERNEL" || true)"
if ! echo "$KERNEL_FILE_INFO" | grep -Eiq 'ELF 64-bit'; then
    echo "error: kernel is not an ELF64 image: $KERNEL_FILE_INFO"
    exit 1
fi
if ! echo "$KERNEL_FILE_INFO" | grep -Eiq '(ARM aarch64|ARM64|AArch64)'; then
    echo "error: kernel is not AArch64: $KERNEL_FILE_INFO"
    echo "hint: rebuild with: make -C kernel ARCH=aarch64 CC=clang"
    exit 1
fi

# Keep Spotlight and fsevents off the 500 MiB ESP and reclaim the space they
# used. Wait until the deployment inputs have passed preflight.
if [ "$(uname -s)" = Darwin ]; then
    mdutil -i off "$ESP_MOUNT" >/dev/null 2>&1 || true
    rm -rf "$ESP_MOUNT/.Spotlight-V100/Store-V1" "$ESP_MOUNT/.Spotlight-V100/Store-V2"
    touch "$ESP_MOUNT/.metadata_never_index" 2>/dev/null || true
    mkdir -p "$ESP_MOUNT/.fseventsd" 2>/dev/null && touch "$ESP_MOUNT/.fseventsd/no_log" 2>/dev/null || true
fi

mkdir -p "$ESP_MOUNT/EFI/BOOT"
mkdir -p "$ESP_MOUNT/boot"
mkdir -p "$ESP_MOUNT/limine"

# Keep the loader this replaces only when it is not an earlier Limine: that
# one is the next deployment's to overwrite, and a copy of it is just less
# room for the image.
if [ -f "$ESP_MOUNT/EFI/BOOT/BOOTAA64.EFI" ] &&
   ! LC_ALL=C grep -aqF "Limine" "$ESP_MOUNT/EFI/BOOT/BOOTAA64.EFI"; then
    COPYFILE_DISABLE=1 cp "$ESP_MOUNT/EFI/BOOT/BOOTAA64.EFI" "$ESP_MOUNT/EFI/BOOT/BOOTAA64.EFI.bak"
fi
if [ "$USE_NATIVE_RESOLUTION" -eq 1 ]; then
    sed '/^[[:space:]]*resolution:/d' "$RUNTIME_CONF" > "$RUNTIME_CONF.next"
    mv -f "$RUNTIME_CONF.next" "$RUNTIME_CONF"
    echo "NATIVE RESOLUTION: no mode switch requested; Limine keeps the firmware's framebuffer"
fi
# Wi-Fi and DCP take over hardware from the boot loader. Offer a recovery
# entry for each enabled driver using the same kernel and initramfs.
WIFI_RECOVERY=0
case " $CMDLINE_EXTRA " in
    *" vinix.apple_wifi=1 "*) WIFI_RECOVERY=1 ;;
esac
if [ "$WIFI_RECOVERY" -eq 1 ] || [ "$APPLE_DCP" = 1 ]; then
    awk -v wifi="$WIFI_RECOVERY" -v dcp="$APPLE_DCP" '
        /^timeout:/ { print "timeout: 5"; next }
        { print }
        /^\// { inside = ($0 == "/Vinix"); next }
        inside { entry = entry $0 "\n" }
        END {
            if (wifi) {
                wifi_entry = entry
                gsub(/ vinix\.apple_wifi=1/, "", wifi_entry)
                printf "\n/Vinix without Wi-Fi\n%s", wifi_entry
            }
            if (dcp == 1) {
                gsub(/ vinix\.display=auto/, "", entry)
                sub(/ vinix\.apple_dcp=1\n/, " vinix.apple_dcp=0\n", entry)
                printf "\n/Vinix without Apple DCP\n%s", entry
            }
        }
    ' "$RUNTIME_CONF" > "$RUNTIME_CONF.next"
    mv -f "$RUNTIME_CONF.next" "$RUNTIME_CONF"
    if [ "$WIFI_RECOVERY" -eq 1 ]; then
        echo 'WI-FI: the boot menu offers "Vinix without Wi-Fi" for 5 seconds'
    fi
    if [ "$APPLE_DCP" = 1 ]; then
        echo 'APPLE DCP: the boot menu offers "Vinix without Apple DCP" for 5 seconds'
    fi
fi
if [ "$USE_DESKTOP_INITRAMFS" -eq 1 ] && [ "$APPLE_DCP" = 1 ]; then
    studio_source="$SCRIPT_DIR/build-support/m1-studio-entry"
    studio_tool="$SCRIPT_DIR/build-support/m1-studio-entry-tool"
    if [ -x "$studio_tool" ]; then
        "$studio_tool" "$RUNTIME_CONF" > "$RUNTIME_CONF.next"
    elif [ -f "$studio_source/main.v" ] &&
         ( . "$SCRIPT_DIR/build-support/find-v.sh" ) >/dev/null 2>&1; then
        "$SCRIPT_DIR/build-support/run-v-tool.sh" "$studio_source" "$RUNTIME_CONF" > "$RUNTIME_CONF.next"
    fi
    if [ -f "$RUNTIME_CONF.next" ]; then
        mv -f "$RUNTIME_CONF.next" "$RUNTIME_CONF"
        echo 'EXTERNAL DISPLAY: the boot menu offers "Vinix on Studio Display"'
    fi
fi
if [ "$USE_EXTERNAL_DISPLAY" -eq 1 ]; then
    echo "EXTERNAL DISPLAY: preserving firmware scanout; Vinix will select the largest GOP framebuffer"
fi

verify_copy() {
    src="$1"
    dst="$2"
    if ! cmp -s "$src" "$dst"; then
        echo "error: $dst does not match $src after copy" >&2
        exit 1
    fi
}

# Prefer a same-filesystem temporary and rename, which keeps the previous boot
# file intact if the copy fails. A 500 MiB ESP cannot hold two successive
# compressed desktop images; after the first deployment, fall back to an
# in-place replacement only when reclaiming the current target makes it fit.
install_verified() {
    src="$1"
    dst="$2"
    label="$3"
    stage="$dst.vinix-new"
    rm -f "$stage"
    # Unchanged since the last deployment: rewriting it would only risk it.
    if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
        echo "$label unchanged"
        return 0
    fi

    size="$(wc -c < "$src" | tr -d ' ')"
    if [ "$size" -gt 4294967295 ]; then
        echo "error: $label is ${size} bytes, above FAT32's single-file limit" >&2
        exit 1
    fi
    avail="$(df -Pk "$ESP_MOUNT" | awk 'NR==2 {print $4 * 1024}')"
    old_size=0
    if [ -f "$dst" ]; then
        old_size="$(wc -c < "$dst" | tr -d ' ')"
    fi

    if [ -n "$avail" ] && [ "$avail" -ge "$size" ]; then
        if ! COPYFILE_DISABLE=1 cp "$src" "$stage"; then
            rm -f "$stage"
            echo "error: failed to stage $label on the ESP" >&2
            exit 1
        fi
        if ! cmp -s "$src" "$stage"; then
            rm -f "$stage"
            echo "error: staged $label does not match its source" >&2
            exit 1
        fi
        sync
        mv -f "$stage" "$dst"
    elif [ -f "$dst" ] && [ -n "$avail" ] && [ $((avail + old_size)) -ge "$size" ]; then
        echo "updating $label in place (ESP is too small to retain the previous copy)"
        if ! COPYFILE_DISABLE=1 cp "$src" "$dst"; then
            echo "error: failed to replace $label on the ESP; the previous copy may be incomplete" >&2
            exit 1
        fi
    else
        echo "error: ESP has ${avail:-unknown} bytes free; cannot install ${size}-byte $label" >&2
        if [ "$old_size" -gt 0 ]; then
            echo "       replacing the existing ${old_size}-byte file would still not fit" >&2
        fi
        echo "hint: macOS data-volume free space is separate from the 500 MiB ESP" >&2
        exit 1
    fi
    verify_copy "$src" "$dst"
}

# Commit boot inputs before configuration. The EFI-app-local configuration is
# installed last because it is Limine's first choice; until that rename, the
# previous configuration continues to name the previous complete payload.
install_verified "$LIMINE_EFI" "$ESP_MOUNT/EFI/BOOT/BOOTAA64.EFI" "Limine EFI"
install_verified "$KERNEL" "$ESP_MOUNT/boot/vinix" "kernel"
install_verified "$INITRAMFS" "$ESP_MOUNT/boot/initramfs.tar" "initramfs"
install_verified "$RUNTIME_CONF" "$ESP_MOUNT/boot/limine.conf" "boot configuration"
install_verified "$RUNTIME_CONF" "$ESP_MOUNT/limine.conf" "root boot configuration"
install_verified "$RUNTIME_CONF" "$ESP_MOUNT/limine/limine.conf" "Limine boot configuration"
install_verified "$RUNTIME_CONF" "$ESP_MOUNT/EFI/BOOT/limine.conf" "EFI boot configuration"

sync

verify_copy "$KERNEL" "$ESP_MOUNT/boot/vinix"
verify_copy "$INITRAMFS" "$ESP_MOUNT/boot/initramfs.tar"
verify_copy "$LIMINE_EFI" "$ESP_MOUNT/EFI/BOOT/BOOTAA64.EFI"

echo "Deployed Vinix boot files to: $ESP_MOUNT"

# Limine prints the ELF entry point on the boot screen. Printing it here too
# is the only easy way to confirm which build actually booted.
kernel_sha="$(shasum -a 256 "$KERNEL" | awk '{print $1}')"
# e_entry is the 8-byte little-endian field at offset 24 of the ELF64 header;
# od -tx8 already renders it host-order, so no byte swapping is needed.
kernel_entry="$(od -An -tx8 -j24 -N8 "$KERNEL" | tr -d ' \n')"
# Limine also prints how many protocol requests it found. Counting the request
# magic in the image gives the number to expect, so a stale kernel with a
# different request set is caught at the boot screen too.
kernel_requests="$(xxd -p "$KERNEL" | tr -d '\n' | grep -o '888b4cdf30ddb1c77bf094a183e8820a' | wc -l | tr -d ' ')"
echo "  kernel sha256: $kernel_sha"
echo "  kernel entry:  0x$kernel_entry"
echo "  kernel limine requests: $kernel_requests (Limine's 'Requests count' line)"
if [ "$INITRAMFS_COMPRESSED" -eq 1 ]; then
    echo "  initramfs:     $(wc -c < "$INITRAMFS") compressed bytes (Limine expands it)"
else
    echo "  initramfs:     $(wc -c < "$INITRAMFS") bytes"
fi
echo "Compare the entry point against Limine's 'ELF entry point' line at boot."
if [ "$USE_EXTERNAL_DISPLAY" -eq 1 ]; then
    cat <<'EXTERNAL_DISPLAY'

Apple Studio Display handoff is enabled. You can either boot with the display
already connected, or connect it after Vinix starts on the M1 Air panel. A
first post-boot connection causes one warm reboot; leave the cable attached so
iBoot/m1n1 can train the link. Clamshell mode is the most reliable way to make
firmware choose the Studio Display as its single output.

Vinix will print "framebuffer: selected GOP ... (external handoff)" once the
kernel owns the selected surface. Unplug/replug of an already handed-off
output is detected and repainted without another reboot.
EXTERNAL_DISPLAY
fi
