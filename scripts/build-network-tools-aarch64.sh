#!/bin/bash
# Stage network-facing developer tools for the Vinix aarch64 (or amd64) userland.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# VINIX_ARCH=x86_64 stages the same layer for amd64; scripts/build-network-tools-amd64.sh
# does that.
VINIX_ARCH="${VINIX_ARCH:-aarch64}"
case "$VINIX_ARCH" in
    aarch64) ARCH_DIR=aarch64 ;;
    x86_64) ARCH_DIR=amd64 ;;
    *) echo "ERROR: unsupported VINIX_ARCH: $VINIX_ARCH" >&2; exit 1 ;;
esac
BUILD_DIR="${VINIX_NETWORK_TOOLS_BUILD_DIR:-$SCRIPT_DIR/build-$ARCH_DIR-network-tools}"
DOWNLOADS="$BUILD_DIR/downloads"
STAGING="$BUILD_DIR/staging"

ALPINE_MIRROR="${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine/v3.21}"
ALPINE_ARCH="$VINIX_ARCH"

for tool in clang curl ld.lld tar; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "missing build tool: $tool" >&2
        exit 1
    fi
done

mkdir -p "$DOWNLOADS"
rm -rf "$STAGING"
mkdir -p "$STAGING"

for repository in main community; do
    index="$DOWNLOADS/${repository}_APKINDEX"
    if [ ! -f "$index" ]; then
        echo "  fetching ${repository} index"
        archive="$DOWNLOADS/${repository}_APKINDEX.tar.gz"
        curl -fL --retry 3 -o "$archive" \
            "$ALPINE_MIRROR/$repository/$ALPINE_ARCH/APKINDEX.tar.gz"
        tar xOf "$archive" APKINDEX > "$index"
    fi
done

ROOT_PACKAGES=(
    alpine-keys
    apk-tools
    ca-certificates
    ca-certificates-bundle
    curl
    git
    iputils-ping
    openssh-client-default
    openssh-keygen
    openssh-server-pam
    xbps
)

echo "=== resolving network developer tools for $ALPINE_ARCH ==="
"$SCRIPT_DIR/build-support/alpine-resolve" \
    --index main "$DOWNLOADS/main_APKINDEX" \
    --index community "$DOWNLOADS/community_APKINDEX" \
    "${ROOT_PACKAGES[@]}" > "$BUILD_DIR/packages"

while IFS=$'\t' read -r repository filename; do
    [ -n "$filename" ] || continue
    archive="$DOWNLOADS/$filename"
    if [ ! -f "$archive" ]; then
        echo "  downloading $filename"
        curl -fL --retry 3 -o "$archive" \
            "$ALPINE_MIRROR/$repository/$ALPINE_ARCH/$filename"
    fi
    echo "  extracting $filename"
    # An apk contains concatenated tar streams (signature, metadata, payload).
    # bsdtar extracts the payload but can return non-zero after it; validate the
    # resulting tools below instead of treating that final warning as failure.
    tar --ignore-zeros -xzf "$archive" -C "$STAGING" 2>/dev/null || true
    rm -f "$STAGING/.PKGINFO" "$STAGING/.SIGN"* "$STAGING/.trigger"* \
        "$STAGING/.pre-"* "$STAGING/.post-"*
done < "$BUILD_DIR/packages"

# Ping uses the kernel's ICMP echo datagrams as an ordinary user.
chmod 0755 "$STAGING/bin/ping"

# OpenSSH chroots its pre-authentication process here. The package is
# extracted directly, so create the directory as part of the image.
install -d -m755 "$STAGING/var/empty"
install -m644 "$SCRIPT_DIR/build-support/sshd/vinix.conf" \
    "$STAGING/etc/ssh/sshd_config.d/90-vinix.conf"
install -m644 "$SCRIPT_DIR/build-support/sshd/vinix-sshd.pam" \
    "$STAGING/etc/pam.d/vinix-sshd"
# Keep the usual command name while letting APK own and update the PAM binary.
ln -s sshd.pam "$STAGING/usr/sbin/sshd"

mkdir -p "$STAGING/etc/apk" "$STAGING/lib/apk/db" \
    "$STAGING/var/cache/apk" "$STAGING/etc/xbps.d" \
    "$STAGING/etc/vinix-pkg" "$STAGING/root" "$STAGING/usr/bin"
printf '%s\n' \
    "$ALPINE_MIRROR/main" \
    "$ALPINE_MIRROR/community" \
    > "$STAGING/etc/apk/repositories"
printf '%s\n' "$ALPINE_ARCH" > "$STAGING/etc/apk/arch"
: > "$STAGING/lib/apk/db/installed"
: > "$STAGING/lib/apk/db/triggers"
: > "$STAGING/etc/apk/world"
# apk's database loader expects an empty tar archive even before any package
# scripts have been installed. Two 512-byte zero records are an empty tar.
dd if=/dev/zero of="$STAGING/lib/apk/db/scripts.tar" bs=1024 count=1 2>/dev/null
# Void publishes x86_64 musl packages under current/musl.
case "$VINIX_ARCH" in
    aarch64) void_repository=https://repo-default.voidlinux.org/current/aarch64 ;;
    x86_64) void_repository=https://repo-default.voidlinux.org/current/musl ;;
esac
printf 'repository=%s\n' "$void_repository" \
    > "$STAGING/etc/xbps.d/00-repository-main.conf"

# pkg registers this already-extracted bootstrap set during its first package
# transaction. GTK is intentionally absent: it is fetched only on request.
printf '%s\n' "${ROOT_PACKAGES[@]}" > "$STAGING/etc/vinix-pkg/base-world"
install -m755 "$SCRIPT_DIR/build-support/vinix-pkg" "$STAGING/usr/bin/pkg"

# Minecraft is an on-demand package rather than part of the base image. Keep
# its small, auditable installer and launch scripts here; `pkg install
# minecraft` downloads the official client and its large asset set only when a
# user asks for it.
mkdir -p "$STAGING/usr/libexec/vinix-minecraft"
"$SCRIPT_DIR/build-support/minecraft/stage" --arch "$VINIX_ARCH" --staging "$STAGING"
install -m755 "$SCRIPT_DIR/build-support/minecraft/run-minecraft" \
    "$STAGING/usr/libexec/vinix-minecraft/run-minecraft"
install -m755 "$SCRIPT_DIR/build-support/minecraft/minecraft-xinitrc" \
    "$STAGING/usr/libexec/vinix-minecraft/minecraft-xinitrc"
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/java-cacerts-stage.v" \
    --arch "$VINIX_ARCH" --staging "$STAGING"

install -m755 "$SCRIPT_DIR/tests/network/tools-smoke.sh" \
    "$STAGING/root/network-tools-smoke.sh"
install -m755 "$SCRIPT_DIR/tests/packages/gtk-smoke.sh" \
    "$STAGING/root/gtk-package-smoke.sh"
install -m755 "$SCRIPT_DIR/tests/packages/gnumeric-smoke.sh" \
    "$STAGING/root/gnumeric-package-smoke.sh"
install -m755 "$SCRIPT_DIR/tests/packages/gimp-smoke.sh" \
    "$STAGING/root/gimp-package-smoke.sh"
install -m755 "$SCRIPT_DIR/tests/packages/blender-smoke.sh" \
    "$STAGING/root/blender-package-smoke.sh"
install -m755 "$SCRIPT_DIR/tests/packages/ffmpeg-smoke.sh" \
    "$STAGING/root/ffmpeg-package-smoke.sh"
install -m755 "$SCRIPT_DIR/tests/packages/sublime-smoke.sh" \
    "$STAGING/root/sublime-package-smoke.sh"
# A persistent /root shadows the copy the image ships there, so the checker the
# guest tests run lives under /usr/share as well.
mkdir -p "$STAGING/usr/share/vinix"
"$SCRIPT_DIR/build-support/build-validation-guest" --arch "$VINIX_ARCH" \
    --output "$STAGING/usr/share/vinix/x-window-check"
install -m755 "$STAGING/usr/share/vinix/x-window-check" "$STAGING/root/x-window-check"
install -m755 "$SCRIPT_DIR/build-support/gimp/run-gimp" \
    "$STAGING/usr/bin/run-gimp"
# Chromium is fetched on demand with `pkg install chromium`, so its launcher,
# managed policy and start page have to be in the base image before the
# package exists. The launcher refuses to start until the package is there.
install -m755 "$SCRIPT_DIR/build-support/chromium/run-chromium" \
    "$STAGING/usr/bin/run-chromium"
install -m755 "$SCRIPT_DIR/tests/packages/chromium-smoke.sh" \
    "$STAGING/root/chromium-package-smoke.sh"
mkdir -p "$STAGING/usr/share/vinix"
install -m644 "$SCRIPT_DIR/tests/browsers/chromium-smoke.html" \
    "$STAGING/usr/share/vinix/chromium-smoke.html"
install -m644 "$SCRIPT_DIR/tests/browsers/chromium-smoke.html" \
    "$STAGING/root/chromium-smoke.html"
mkdir -p "$STAGING/etc/chromium/policies/managed"
install -m644 "$SCRIPT_DIR/build-support/chromium/policies.json" \
    "$STAGING/etc/chromium/policies/managed/vinix.json"
mkdir -p "$STAGING/etc/gimp/2.0"
install -m644 "$SCRIPT_DIR/build-support/gimp/vinix-gimprc" \
    "$STAGING/etc/gimp/2.0/vinix-gimprc"
install -m644 "$SCRIPT_DIR/build-support/gimp/vinix-sessionrc" \
    "$STAGING/etc/gimp/2.0/vinix-sessionrc"
clang -target "$VINIX_ARCH-linux-musl" -fPIC -ffreestanding -fno-stack-protector \
    -nostdlib -c "$SCRIPT_DIR/tests/packages/gtk-smoke-auto-close.c" \
    -o "$BUILD_DIR/gtk-smoke-auto-close.o"
ld.lld -shared -soname libgtk-smoke-auto-close.so \
    -o "$STAGING/root/libgtk-smoke-auto-close.so" \
    "$BUILD_DIR/gtk-smoke-auto-close.o"

# musl opens shared objects without following links on Vinix. Materialize
# library links, but preserve Git's many executable links to its main binary.
find "$STAGING/lib" "$STAGING/usr/lib" -type l 2>/dev/null | \
while IFS= read -r link; do
    target=$(readlink "$link")
    case "$target" in
        /*) real="$STAGING$target" ;;
        *)  real="$(dirname "$link")/$target" ;;
    esac
    if [ -f "$real" ]; then
        rm "$link"
        cp "$real" "$link"
    fi
done

for binary in curl git ssh ssh-keygen apk pkg xbps-query; do
    if [ ! -x "$STAGING/usr/bin/$binary" ] \
        && [ ! -x "$STAGING/usr/sbin/$binary" ] \
        && [ ! -x "$STAGING/sbin/$binary" ]; then
        echo "missing staged binary: $binary" >&2
        exit 1
    fi
done

for path in usr/sbin/sshd usr/lib/ssh/sshd-session.pam; do
    if [ ! -x "$STAGING/$path" ]; then
        echo "missing staged OpenSSH executable: $path" >&2
        exit 1
    fi
done

if [ ! -s "$STAGING/root/libgtk-smoke-auto-close.so" ]; then
    echo "missing GTK smoke-test timeout helper" >&2
    exit 1
fi

if [ -e "$STAGING/usr/bin/gtk3-demo" ] \
    || [ -e "$STAGING/usr/bin/gnumeric" ] \
    || [ -e "$STAGING/usr/bin/gimp" ] \
    || [ -e "$STAGING/usr/bin/blender" ] \
    || [ -e "$STAGING/usr/bin/ffmpeg" ] \
    || find "$STAGING/lib" "$STAGING/usr/lib" -name 'libgtk-3.so*' \
        -print -quit 2>/dev/null | grep -q .; then
    echo "GTK, Gnumeric, GIMP, Blender, and FFmpeg must not be preinstalled in the network/package layer" >&2
    exit 1
fi

PROVENANCE_TMP="$(mktemp "$BUILD_DIR/.alpine-network.XXXXXX")"
trap 'rm -f "$PROVENANCE_TMP"' EXIT
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/alpine-provenance.v" \
    "$ALPINE_ARCH" "$ALPINE_MIRROR" "$BUILD_DIR/packages" "$DOWNLOADS" > "$PROVENANCE_TMP"
install -d -m755 "$STAGING/usr/share/vinix/provenance"
install -m644 "$PROVENANCE_TMP" "$STAGING/usr/share/vinix/provenance/alpine-network.json"

echo
echo "staged: $(du -sh "$STAGING" | cut -f1)"
echo "packages: $(wc -l < "$BUILD_DIR/packages" | tr -d ' ')"
