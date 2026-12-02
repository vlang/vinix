#!/bin/bash
# Assemble an amd64 ISO around an already-built kernel and initramfs. It boots
# through either BIOS or UEFI, from a CD or written to a disk: VirtualBox VMs
# start in BIOS mode unless EFI is switched on. Limine's pinned release
# binaries are downloaded directly; only its small host installer is compiled.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${VINIX_AMD64_ISO_BUILD_DIR:-$SCRIPT_DIR/build-amd64-iso}"
KERNEL="${VINIX_AMD64_KERNEL:-$SCRIPT_DIR/build-amd64-kernel/bin/vinix}"
INITRAMFS="${VINIX_AMD64_INITRAMFS:-$SCRIPT_DIR/build-amd64-userland/initramfs.tar}"
OUTPUT_ISO="${VINIX_AMD64_ISO:-$SCRIPT_DIR/vinix.iso}"
. "$SCRIPT_DIR/build-support/limine-binary.sh"

case "$BUILD_DIR" in
    ''|/|"$SCRIPT_DIR")
        echo "ERROR: refusing unsafe amd64 ISO build directory: $BUILD_DIR" >&2
        exit 1
        ;;
esac
mkdir -p "$BUILD_DIR"
ISO_STAGING_DIR="$(mktemp -d "$BUILD_DIR/.iso-staging.XXXXXX")"
ISO_ROOT="$ISO_STAGING_DIR/iso-root"
IMAGE_ID_DIR="$ISO_STAGING_DIR/image-id"
OUTPUT_ISO_TMP=""
cleanup() {
    rm -rf "$ISO_STAGING_DIR"
    if [ -n "$OUTPUT_ISO_TMP" ]; then
        rm -f "$OUTPUT_ISO_TMP"
    fi
}
trap cleanup EXIT

for command_name in cc curl xorriso mformat mmd mcopy; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "ERROR: required command not found: $command_name" >&2
        exit 1
    }
done
for input in "$KERNEL" "$INITRAMFS"; do
    if [ ! -f "$input" ]; then
        echo "ERROR: required ISO input not found: $input" >&2
        exit 1
    fi
done

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

LIMINE_ARCHIVE="$(limine_binary_archive "$BUILD_DIR/limine")"
LIMINE_DIR="$(limine_binary_dir "$BUILD_DIR/limine")"

# The host tool that writes the BIOS boot sector of a hybrid image.
LIMINE_TOOL="$BUILD_DIR/limine/limine-$LIMINE_BINARY_VERSION"
if [ ! -x "$LIMINE_TOOL" ]; then
    echo "==> Building the Limine host installer..."
    cc -O2 -std=c99 -D_FILE_OFFSET_BITS=64 -o "$LIMINE_TOOL" "$LIMINE_DIR/limine.c"
fi

mkdir -p "$ISO_ROOT/boot" "$ISO_ROOT/EFI/BOOT"
install -m644 "$KERNEL" "$ISO_ROOT/boot/vinix"
install -m644 "$INITRAMFS" "$ISO_ROOT/boot/initramfs.tar"
# Record the image identity in /.vinix-image-id. The legacy boot entry uses
# it to tell whether an earlier whole-disk installation needs an update.
mkdir -p "$IMAGE_ID_DIR"
sha256_file "$INITRAMFS" | cut -c1-16 > "$IMAGE_ID_DIR/.vinix-image-id"
install -m644 "$LIMINE_DIR/limine-uefi-cd.bin" "$ISO_ROOT/boot/limine-uefi-cd.bin"
install -m644 "$LIMINE_DIR/limine-bios-cd.bin" "$ISO_ROOT/boot/limine-bios-cd.bin"
install -m644 "$LIMINE_DIR/limine-bios.sys" "$ISO_ROOT/boot/limine-bios.sys"
install -m644 "$LIMINE_DIR/BOOTX64.EFI" "$ISO_ROOT/EFI/BOOT/BOOTX64.EFI"
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/isoboot/main.v" \
    "$ISO_ROOT" "$ISO_ROOT/EFI/BOOT/BOOTX64.EFI" "$LIMINE_TOOL" \
    "$ISO_ROOT/boot/limine-bios.sys" "${VINIX_CMDLINE:-}" "$IMAGE_ID_DIR"
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/limine-provenance.v" \
    "$ISO_ROOT" x86_64 "$LIMINE_BINARY_VERSION" "$LIMINE_ARCHIVE" \
    "$LIMINE_BINARY_SHA256" "$LIMINE_SOURCE_SHA256" "$LIMINE_DIR" ''
# Ship the image gzip-compressed, as Ubuntu, Debian and Arch ship their
# initramfs compressed: the bootloader reads about a third of the bytes and the
# kernel inflates them (kernel/initramfs/gzip.v). The header's comment field
# carries the image id, so a machine booting the system installed on its disk
# can compare ids without inflating the image.
echo "==> Compressing the image..."
gzip -9 -n -c "$ISO_ROOT/boot/initramfs.tar" > "$ISO_ROOT/boot/initramfs.plain.gz"
if [ "$(od -An -tx1 -j3 -N1 "$ISO_ROOT/boot/initramfs.plain.gz" | tr -d ' \n')" != 00 ]; then
    echo "ERROR: gzip -n wrote optional header fields; cannot add the image id" >&2
    exit 1
fi
{
    # ID1 ID2, deflate, FCOMMENT, no mtime, maximum compression, Unix.
    printf '\037\213\010\020\000\000\000\000\002\003'
    printf 'vinix-image-id=%s\000' "$(cat "$IMAGE_ID_DIR/.vinix-image-id")"
    tail -c +11 "$ISO_ROOT/boot/initramfs.plain.gz"
} > "$ISO_ROOT/boot/initramfs.tar.gz"
rm -f "$ISO_ROOT/boot/initramfs.tar" "$ISO_ROOT/boot/initramfs.plain.gz"

mkdir -p "$(dirname "$OUTPUT_ISO")"
OUTPUT_ISO_TMP="$(mktemp "$(dirname "$OUTPUT_ISO")/.vinix-amd64.iso.XXXXXX")"
echo "==> Assembling $OUTPUT_ISO..."
ISO_STARTUP=()
ISO_TIMES=()
if [ -f "$ISO_STAGING_DIR/iso-metadata" ]; then
    read -r ISO_DATE GPT_GUID < "$ISO_STAGING_DIR/iso-metadata"
    export TZ=UTC0 LC_ALL=C
    ISO_STARTUP=(-no_rc)
    ISO_TIMES=("--modification-date=$ISO_DATE" --set_all_file_dates "$ISO_DATE"
        --gpt_disk_guid "$GPT_GUID")
fi
# ISO level 3 lets the initramfs grow past 4 GiB.
xorriso ${ISO_STARTUP[@]+"${ISO_STARTUP[@]}"} -as mkisofs -iso-level 3 -R -r -J \
    ${ISO_TIMES[@]+"${ISO_TIMES[@]}"} \
    -b boot/limine-bios-cd.bin \
    -no-emul-boot -boot-load-size 4 -boot-info-table \
    --efi-boot boot/limine-uefi-cd.bin \
    -efi-boot-part --efi-boot-image --protective-msdos-label \
    "$ISO_ROOT" -o "$OUTPUT_ISO_TMP"
"$LIMINE_TOOL" bios-install "$OUTPUT_ISO_TMP"
mv -f "$OUTPUT_ISO_TMP" "$OUTPUT_ISO"
echo "    $OUTPUT_ISO ($(wc -c < "$OUTPUT_ISO" | tr -d ' ') bytes)"
