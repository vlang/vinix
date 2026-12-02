#!/bin/bash
# Assemble the aarch64 Vinix userland from official Alpine binaries.
#
# The base filesystem, BusyBox, musl, Linux headers, and optional guest GCC
# come from Alpine packages. The ABI-compatible musl loader and static libc
# are rebuilt with Vinix allocation reuse; the command suite and GCC stay packaged.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
if [ -x "$SCRIPT_DIR/link-worktree-build-dirs.sh" ]; then
    "$SCRIPT_DIR/link-worktree-build-dirs.sh"
fi

BUILD_DIR="${VINIX_AARCH64_USERLAND_BUILD_DIR:-$SCRIPT_DIR/build-aarch64-userland}"
DOWNLOADS="$BUILD_DIR/downloads"
STAGING="$BUILD_DIR/staging"
DEVTOOLS_STAGING="$BUILD_DIR/alpine-devtools"
DEVTOOLS_ARCHIVE="$BUILD_DIR/alpine-devtools.tar"
INIT_DIR="$SCRIPT_DIR/build-support/init-aarch64"
INITRAMFS="${VINIX_AARCH64_INITRAMFS:-$INIT_DIR/initramfs.tar}"

ALPINE_VERSION="${ALPINE_VERSION:-3.21.7}"
ALPINE_BRANCH="${ALPINE_BRANCH:-v3.21}"
ALPINE_MIRROR="${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine}"
ALPINE_ARCH=aarch64
ALPINE_SHA256="${ALPINE_SHA256:-d1d1a3fae5f4d6146e9742790a47fcb116199622cfb8439f218a4d5fbe5000da}"
ALPINE_DEVTOOLS="${VINIX_ALPINE_DEVTOOLS:-1}"
ALPINE_BASE_ONLY="${VINIX_ALPINE_BASE_ONLY:-0}"
ARCHIVE="alpine-minirootfs-${ALPINE_VERSION}-${ALPINE_ARCH}.tar.gz"
ARCHIVE_PATH="$DOWNLOADS/$ARCHIVE"
REPOSITORY_ROOT="$ALPINE_MIRROR/$ALPINE_BRANCH"

DEVTOOLS_ONLY=0
if [ "$#" -gt 0 ]; then
    if [ "$#" -ne 1 ] || [ "$1" != --devtools-only ]; then
        echo "usage: $0 [--devtools-only]" >&2
        exit 2
    fi
    if [ "$ALPINE_DEVTOOLS" != 1 ]; then
        echo "ERROR: --devtools-only requires VINIX_ALPINE_DEVTOOLS=1" >&2
        exit 2
    fi
    DEVTOOLS_ONLY=1
fi

PYTHON_STAGING="${VINIX_PYTHON_STAGING:-$SCRIPT_DIR/build-aarch64-python/staging}"
RUBY_STAGING="${VINIX_RUBY_STAGING:-$SCRIPT_DIR/build-aarch64-ruby/staging}"
GO_STAGING="${VINIX_GO_STAGING:-$SCRIPT_DIR/build-aarch64-go/staging}"
JAVA_STAGING="${VINIX_JAVA_STAGING:-$SCRIPT_DIR/build-aarch64-java/staging}"
NETWORK_TOOLS_STAGING="${VINIX_NETWORK_TOOLS_STAGING:-$SCRIPT_DIR/build-aarch64-network-tools/staging}"
DEVELOPER_TOOLS_STAGING="${VINIX_DEVELOPER_TOOLS_STAGING:-$SCRIPT_DIR/build-aarch64-developer-tools/staging}"
VLANG_STAGING="${VINIX_VLANG_STAGING:-$SCRIPT_DIR/build-aarch64-v/staging}"
FIREFOX_STAGING="${VINIX_FIREFOX_STAGING:-$SCRIPT_DIR/build-aarch64-firefox/staging}"
MINECRAFT_STAGING="${VINIX_MINECRAFT_STAGING:-$SCRIPT_DIR/build-aarch64-minecraft/staging}"
CLAUDE_STAGING="${VINIX_CLAUDE_STAGING:-$SCRIPT_DIR/build-aarch64-claude/staging}"
X86_TRANSLATION_STAGING="${VINIX_X86_TRANSLATION_STAGING:-$SCRIPT_DIR/build-aarch64-x86-translation/staging}"

case "$BUILD_DIR" in
    ''|/|"$SCRIPT_DIR")
        echo "ERROR: refusing unsafe aarch64 userland build directory: $BUILD_DIR" >&2
        exit 1
        ;;
esac

for tool in curl file tar; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "missing build tool: $tool" >&2
        exit 1
    fi
done

merge_staging_tree() {
    local overlay="$1"
    local source relative destination

    # macOS cp follows an existing destination symlink. BusyBox installs many
    # command names as symlinks, so replacing one with a real GNU executable
    # would otherwise overwrite /bin/busybox itself.
    while IFS= read -r -d '' source; do
        relative="${source#"$overlay/"}"
        destination="$STAGING/$relative"
        if [ -L "$destination" ]; then
            rm -f "$destination"
        fi
    done < <(find "$overlay" -mindepth 1 -print0)

    cp -a "$overlay/." "$STAGING/"
}

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

fetch_alpine_indexes() {
    local repository archive index
    for repository in main community; do
        archive="$DOWNLOADS/${repository}_APKINDEX.tar.gz"
        index="$DOWNLOADS/${repository}_APKINDEX"
        if [ ! -f "$index" ]; then
            echo "    fetching Alpine ${repository} index"
            curl -fL --retry 3 \
                "$REPOSITORY_ROOT/$repository/$ALPINE_ARCH/APKINDEX.tar.gz" \
                -o "$archive"
            tar xOf "$archive" APKINDEX > "$index"
        fi
    done
}

stage_alpine_packages() {
    local destination="$1" layer="$2" repository filename package_archive
    shift 2

    fetch_alpine_indexes
    "$SCRIPT_DIR/build-support/alpine-resolve" \
        --index main "$DOWNLOADS/main_APKINDEX" \
        --index community "$DOWNLOADS/community_APKINDEX" \
        "$@" > "$BUILD_DIR/packages"

    while IFS=$'\t' read -r repository filename; do
        [ -n "$filename" ] || continue
        package_archive="$DOWNLOADS/$filename"
        if [ ! -f "$package_archive" ]; then
            echo "    downloading $filename"
            curl -fL --retry 3 \
                "$REPOSITORY_ROOT/$repository/$ALPINE_ARCH/$filename" \
                -o "$package_archive"
        fi
        echo "    extracting $filename"
        # APK signatures, metadata, and payload are concatenated tar streams.
        # bsdtar extracts the payload but can report the trailing stream. Do
        # not use its short -i option here: unlike GNU tar's --ignore-zeros,
        # that option can leave the payload unextracted on macOS.
        tar -xzf "$package_archive" -C "$destination" 2>/dev/null || true
        rm -f "$destination/.PKGINFO" "$destination/.SIGN"* \
            "$destination/.trigger"* "$destination/.pre-"* "$destination/.post-"*
    done < "$BUILD_DIR/packages"

    "$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/alpine-provenance.v" \
        stage "$layer" "$destination" "$ALPINE_ARCH" "$REPOSITORY_ROOT" "$BUILD_DIR/packages" "$DOWNLOADS"
}

stage_devtools() (
    local temporary
    if [ "${SOURCE_DATE_EPOCH+x}" = x ]; then
        umask 022
    fi
    echo "==> Staging Alpine's prebuilt C/C++ toolchain..."
    rm -rf "$DEVTOOLS_STAGING"
    mkdir -p "$DEVTOOLS_STAGING"
    # The compact desktop extracts this archive instead of the complete base
    # image, so include Vim and btop with their runtime dependencies.
    stage_alpine_packages "$DEVTOOLS_STAGING" toolchain build-base vim btop
    temporary="$(mktemp "$BUILD_DIR/.alpine-devtools.tar.XXXXXX")"
    if [ "${SOURCE_DATE_EPOCH+x}" = x ]; then
        if ! "$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/pack-devtools.v" \
            "$DEVTOOLS_STAGING" "$temporary"; then
            rm -f "$temporary"
            return 1
        fi
    elif ! COPYFILE_DISABLE=1 tar --format=ustar -cf "$temporary" -C "$DEVTOOLS_STAGING" .; then
        rm -f "$temporary"
        return 1
    fi
    mv -f "$temporary" "$DEVTOOLS_ARCHIVE"
)

mkdir -p "$DOWNLOADS"
if [ "$DEVTOOLS_ONLY" = 1 ]; then
    stage_devtools
    echo "    $DEVTOOLS_ARCHIVE"
    exit 0
fi
if [ ! -f "$ARCHIVE_PATH" ]; then
    echo "==> Fetching Alpine ${ALPINE_VERSION} aarch64 minirootfs..."
    curl -fL --retry 3 \
        "$REPOSITORY_ROOT/releases/$ALPINE_ARCH/$ARCHIVE" \
        -o "$ARCHIVE_PATH"
fi

ARCHIVE_ACTUAL_SHA256="$(sha256_file "$ARCHIVE_PATH")"
if [ "$ARCHIVE_ACTUAL_SHA256" != "$ALPINE_SHA256" ]; then
    echo "ERROR: Alpine minirootfs checksum mismatch." >&2
    echo "Expected: $ALPINE_SHA256" >&2
    echo "Actual:   $ARCHIVE_ACTUAL_SHA256" >&2
    exit 1
fi

echo "==> Staging the Alpine aarch64 userland..."
rm -rf "$STAGING"
mkdir -p "$STAGING"
tar -xzf "$ARCHIVE_PATH" -C "$STAGING"
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/alpine-provenance.v" \
    stage-minirootfs "$STAGING" "$ALPINE_ARCH" "$REPOSITORY_ROOT" "$ARCHIVE_PATH" "$ALPINE_SHA256"

if [ "$ALPINE_DEVTOOLS" = 1 ]; then
    stage_devtools
    merge_staging_tree "$DEVTOOLS_STAGING"
else
    echo "==> Skipping guest development tools (VINIX_ALPINE_DEVTOOLS=0)"
    : > "$BUILD_DIR/packages"
    rm -f "$DEVTOOLS_ARCHIVE"
fi

echo "==> Staging Zsh, Vim, btop, and Oh My Zsh..."
stage_alpine_packages "$STAGING" utilities zsh vim btop
"$SCRIPT_DIR/build-support/stage-oh-my-zsh.sh" "$STAGING" "$DOWNLOADS"

# Vinix starts /sbin/init directly. Keep the base userland entirely Alpine:
# this shell script is interpreted by Alpine's stock /bin/busybox.
rm -f "$STAGING/sbin/init"
install -m755 "$SCRIPT_DIR/build-support/init-aarch64/alpine-init" \
    "$STAGING/sbin/init"
mkdir -p "$STAGING/dev" "$STAGING/proc" "$STAGING/sys" "$STAGING/tmp" \
    "$STAGING/root" "$STAGING/var/log" "$STAGING/var/run"
chmod 1777 "$STAGING/tmp"

cat > "$STAGING/etc/profile" << 'EOF'
export PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
export HOME=/root
export TERM=linux
export LANG=${LANG:-C.UTF-8}
export PS1='vinix# '
export LD_LIBRARY_PATH=/usr/lib:/usr/lib/xorg/modules
export LIBGL_DRIVERS_PATH=/usr/lib/xorg/modules/dri:/usr/lib/dri
export SSL_CA_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
export XBPS_ARCH=aarch64
EOF

rm -f "$STAGING/root/hello.c"
install -m644 "$SCRIPT_DIR/build-support/userland-demo/hello-aarch64.v" "$STAGING/root/hello.v"

if [ ! -x "$STAGING/bin/busybox" ] ||
   [ ! -e "$STAGING/lib/ld-musl-aarch64.so.1" ] ||
   [ ! -x "$STAGING/usr/bin/vim" ] ||
   [ ! -x "$STAGING/usr/bin/btop" ]; then
    echo "ERROR: Alpine base userland is incomplete" >&2
    exit 1
fi
if [ "$ALPINE_DEVTOOLS" = 1 ] && [ ! -x "$STAGING/usr/bin/gcc" ]; then
    echo "ERROR: Alpine build-base did not provide /usr/bin/gcc" >&2
    exit 1
fi

file "$STAGING/bin/busybox" "$STAGING/lib/ld-musl-aarch64.so.1"

# ── Optional runtime overlays ──
if [ "$ALPINE_BASE_ONLY" != 1 ]; then
X11_STAGING="${VINIX_X11_STAGING:-$SCRIPT_DIR/build-aarch64-x11/staging}"
X11_SYSROOT="${VINIX_GPU_SYSROOT:-$SCRIPT_DIR/build-aarch64-x11/sysroot}"
if [ -d "$X11_STAGING/usr/bin" ] && [ -f "$X11_STAGING/usr/bin/Xorg" ]; then
    echo "==> Integrating X11..."

    # Dynamic linker
    mkdir -p "$STAGING/lib"
    cp -a "$X11_STAGING/lib/"* "$STAGING/lib/"

    # Binaries
    mkdir -p "$STAGING/usr/bin"
    cp -a "$X11_STAGING/usr/bin/"* "$STAGING/usr/bin/"
    # Fallback: if mesa-demos triangle wasn't staged, pull it from sysroot.
    if [ -f "$X11_SYSROOT/usr/bin/tri" ] && [ ! -f "$STAGING/usr/bin/tri" ]; then
        cp -a "$X11_SYSROOT/usr/bin/tri" "$STAGING/usr/bin/"
    fi

    # Shared libraries
    mkdir -p "$STAGING/usr/lib"
    cp -a "$X11_STAGING/usr/lib/"*.so* "$STAGING/usr/lib/" 2>/dev/null || true
    # Mesa runtime pieces live in sysroot subdirs (not in x11 staging .so copy above).
    # Copy both trees (if present) to avoid stale/empty dirs masking real content.
    if [ -d "$X11_SYSROOT/usr/lib/dri" ]; then
        cp -a "$X11_SYSROOT/usr/lib/dri" "$STAGING/usr/lib/"
    fi
    if [ -d "$X11_STAGING/usr/lib/dri" ]; then
        cp -a "$X11_STAGING/usr/lib/dri" "$STAGING/usr/lib/"
    fi
    if [ -d "$X11_SYSROOT/usr/lib/gallium-pipe" ]; then
        cp -a "$X11_SYSROOT/usr/lib/gallium-pipe" "$STAGING/usr/lib/"
    fi
    if [ -d "$X11_STAGING/usr/lib/gallium-pipe" ]; then
        cp -a "$X11_STAGING/usr/lib/gallium-pipe" "$STAGING/usr/lib/"
    fi

    # Development headers for in-guest OpenGL builds (triangle demo, etc.)
    mkdir -p "$STAGING/usr/include"
    for incdir in EGL GL GLES2 GLES3 KHR X11; do
        if [ -d "$X11_STAGING/usr/include/$incdir" ]; then
            cp -a "$X11_STAGING/usr/include/$incdir" "$STAGING/usr/include/"
        elif [ -d "$X11_SYSROOT/usr/include/$incdir" ]; then
            cp -a "$X11_SYSROOT/usr/include/$incdir" "$STAGING/usr/include/"
        fi
    done

    # Resolve .so symlinks to regular files.
    # musl ld.so (1.2.4+) opens libraries with O_NOFOLLOW, so symlinks can
    # fail with ELOOP when libraries/drivers are dlopen'd at runtime.
    resolve_so_symlinks() {
        local tree="$1"
        [ -d "$tree" ] || return 0
        find "$tree" -type l -name '*.so*' | while IFS= read -r link; do
            [ -L "$link" ] || continue
            target=$(readlink "$link")
            if [ "${target#/}" != "$target" ]; then
                real="$STAGING$target"
            else
                real="$(cd "$(dirname "$link")" && realpath -q "$target" 2>/dev/null || echo "$(dirname "$link")/$target")"
            fi
            if [ -f "$real" ]; then
                rm "$link"
                cp "$real" "$link"
            fi
        done
    }
    # Xorg modules (drivers, extensions, dri, helper libs)
    mkdir -p "$STAGING/usr/lib/xorg"
    cp -a "$X11_STAGING/usr/lib/xorg/modules" "$STAGING/usr/lib/xorg/"
    if [ -d "$X11_SYSROOT/usr/lib/xorg/modules/dri" ]; then
        cp -a "$X11_SYSROOT/usr/lib/xorg/modules/dri" "$STAGING/usr/lib/xorg/modules/"
    fi
    resolve_so_symlinks "$STAGING/usr/lib"
    resolve_so_symlinks "$STAGING/lib"
    resolve_so_symlinks "$STAGING/usr/lib/xorg/modules"
    resolve_so_symlinks "$STAGING/usr/lib/dri"
    resolve_so_symlinks "$STAGING/usr/lib/gallium-pipe"

    # XKB data
    mkdir -p "$STAGING/usr/share/X11"
    cp -a "$X11_STAGING/usr/share/X11/xkb" "$STAGING/usr/share/X11/"

    # Fonts
    mkdir -p "$STAGING/usr/share/fonts/X11"
    if [ -d "$X11_STAGING/usr/share/fonts/X11" ]; then
        cp -a "$X11_STAGING/usr/share/fonts/X11/"* "$STAGING/usr/share/fonts/X11/" 2>/dev/null || true
    fi

    # Fontconfig
    cp -a "$X11_STAGING/etc/fonts" "$STAGING/etc/" 2>/dev/null || true

    for receipt in alpine-x11.json alpine-x11-legacy-glx.json; do
        source_receipt="$X11_STAGING/usr/share/vinix/provenance/$receipt"
        if [ -f "$source_receipt" ]; then
            mkdir -p "$STAGING/usr/share/vinix/provenance"
            install -m644 "$source_receipt" "$STAGING/usr/share/vinix/provenance/$receipt"
        fi
    done

    # Xorg config
    mkdir -p "$STAGING/etc/X11"
    cat > "$STAGING/etc/X11/xorg.conf" << 'XCONF'
Section "ServerFlags"
    Option "AllowEmptyInput" "true"
    Option "AllowIndirectGLXProtocol" "on"
    Option "IndirectGLX" "on"
EndSection

Section "Module"
    Load "glx"
EndSection

Section "Device"
    Identifier "Card0"
    Driver "fbdev"
EndSection
XCONF

    # .xinitrc for xclock demo
    mkdir -p "$STAGING/root"
    cat > "$STAGING/root/.xinitrc" << 'XINITRC'
#!/bin/sh
exec xclock -geometry 400x400+50+50
XINITRC
    chmod +x "$STAGING/root/.xinitrc"

    # Package maintained V demos and native C build artifacts for guest GCC.
    "$SCRIPT_DIR/gl-triangle/stage" \
        "$STAGING/usr/share/examples/gl-triangle" --arch arm64
    cp "$STAGING/usr/share/examples/gl-triangle/legacy_triangle.c" \
        "$STAGING/root/gl_triangle.c"

    # Helper that compiles and launches the triangle under Xorg.
cat > "$STAGING/usr/bin/run-gl-triangle" << 'GLRUN'
#!/bin/sh
set -e

# Prefer the render-only Apple GPU path when its Mesa runtime and DRM node are
# present.  It displays through /dev/fb0 and deliberately bypasses Xorg.
if [ "${VINIX_FORCE_SOFTWARE_GL:-0}" != "1" ] \
    && [ -e /dev/dri/renderD128 ] \
    && [ -x /usr/bin/run-gl-triangle-agx ] \
    && [ -x /usr/bin/gl-triangle-agx ]; then
    exec /usr/bin/run-gl-triangle-agx "$@"
fi

target="/usr/bin/tri"
compile_log="/tmp/run-gl-triangle-compile.log"

compile_source=0
if [ "${1:-}" = "--compile" ]; then
    compile_source=1
fi

if [ "$compile_source" -eq 1 ] && [ -f /root/gl_triangle.c ]; then
    echo "run-gl-triangle: compiling /root/gl_triangle.c ..."
    if gcc /root/gl_triangle.c -std=gnu11 -fwrapv -fno-strict-aliasing -O2 -I/usr/include -I/usr/share/examples/gl-triangle -L/usr/lib -o /root/gl_triangle -lglut -lGL -lX11 -lm >"$compile_log" 2>&1; then
        target="/root/gl_triangle"
    else
        echo "run-gl-triangle: guest linker cannot link Alpine RELR shared libs; falling back to /usr/bin/tri"
        echo "run-gl-triangle: compile log: $compile_log"
    fi
else
    echo "run-gl-triangle: using prebuilt /usr/bin/tri (pass --compile to try source build)"
fi

if [ ! -x "$target" ]; then
    echo "run-gl-triangle: no runnable triangle binary found ($target)"
    exit 1
fi

cat > /tmp/.xinitrc.gl << EOF
#!/bin/sh
exec "$target"
EOF
chmod +x /tmp/.xinitrc.gl

if [ "${VINIX_FORCE_SOFTWARE_GL:-1}" = "1" ]; then
    export LIBGL_ALWAYS_SOFTWARE=1
    export MESA_LOADER_DRIVER_OVERRIDE="${MESA_LOADER_DRIVER_OVERRIDE:-swrast}"
fi
if [ "${VINIX_FORCE_INDIRECT_GL:-1}" = "1" ]; then
    export LIBGL_ALWAYS_INDIRECT=1
fi
export LIBGL_DRIVERS_PATH="${LIBGL_DRIVERS_PATH:-/usr/lib/xorg/modules/dri:/usr/lib/dri}"
echo "run-gl-triangle: starting X11 session"
exec /usr/bin/startx /tmp/.xinitrc.gl
GLRUN
    chmod +x "$STAGING/usr/bin/run-gl-triangle"

    # /tmp needs to exist and be writable for X11 sockets
    mkdir -p "$STAGING/tmp/.X11-unix"

    # /var/lib/xkb needed for XKB compiled keymaps
    mkdir -p "$STAGING/var/lib/xkb"

    # Direct launcher — bypasses xinit (which has a UDF crash on aarch64) and
    # stops Xorg when its client exits so a native compositor can reclaim fb0.
    install -m755 "$SCRIPT_DIR/build-support/xorg-server/startx" \
        "$STAGING/usr/bin/startx"

    # musl dynamic linker library search path config
    # Xorg modules (libfbdevhw.so etc.) live in /usr/lib/xorg/modules/
    # and are DT_NEEDED by drivers loaded via dlopen
    cat > "$STAGING/etc/ld-musl-aarch64.path" << 'LDPATH'
/lib
/usr/lib
/usr/lib/xorg/modules
LDPATH

    # Generate fonts.dir for the misc font directory.
    # Prefer the Docker-generated fonts.dir (has correct XLFD names from mkfontdir).
    # Fall back to a simplified generator if Docker version not available.
    if [ -d "$STAGING/usr/share/fonts/X11/misc" ]; then
        FONT_DIR="$STAGING/usr/share/fonts/X11/misc"
        if [ -f "$FONT_DIR/fonts.dir" ] && [ "$(head -1 "$FONT_DIR/fonts.dir")" -gt 10 ] 2>/dev/null; then
            FONT_COUNT=$(head -1 "$FONT_DIR/fonts.dir")
            echo "    Using existing fonts.dir ($FONT_COUNT fonts)"
        else
            cd "$FONT_DIR"
            FONT_COUNT=$(ls *.pcf.gz 2>/dev/null | wc -l | tr -d ' ')
            echo "$FONT_COUNT" > fonts.dir
            for f in *.pcf.gz; do
                [ -f "$f" ] || continue
                basename="${f%.pcf.gz}"
                echo "$f -misc-$basename-medium-r-normal--0-0-0-0-c-0-iso8859-1" >> fonts.dir
            done
            cd "$STAGING"
            echo "    Generated fonts.dir ($FONT_COUNT fonts)"
        fi
        # Ensure fonts.alias exists
        if [ ! -f "$FONT_DIR/fonts.alias" ]; then
            cat > "$FONT_DIR/fonts.alias" << 'FONTALIAS'
fixed	-misc-fixed-medium-r-semicondensed--13-120-75-75-c-60-iso8859-1
cursor	cursor
FONTALIAS
            echo "    Created fonts.alias"
        fi
    fi

    X11_SIZE=$(du -sh "$X11_STAGING" | cut -f1)
    echo "    X11 files integrated ($X11_SIZE)"
else
    echo "==> X11 staging not found, skipping (run scripts/build-x11-aarch64.sh first)"
fi

# Firefox brings its GTK/X11 client-side dependency closure. Images leave it
# out (the first-run app page and `pkg install firefox` fetch it), so merge it
# only on request, and before Asahi so the hardware-specific Mesa runtime
# remains authoritative on M1.
if [ "${VINIX_WITH_FIREFOX:-0}" = 1 ]; then
    if [ ! -x "$FIREFOX_STAGING/usr/bin/run-firefox" ]; then
        echo "ERROR: VINIX_WITH_FIREFOX=1 needs $FIREFOX_STAGING; run scripts/build-firefox-aarch64.sh first" >&2
        exit 1
    fi
    echo "==> Integrating Firefox ESR runtime..."
    merge_staging_tree "$FIREFOX_STAGING"
fi

# Minecraft renders with Mesa's software rasteriser. Merge it before Asahi so
# the hardware-specific Mesa userspace remains the final graphics implementation.
if [ -x "$MINECRAFT_STAGING/usr/bin/minecraft" ]; then
    echo "==> Integrating Minecraft runtime..."
    merge_staging_tree "$MINECRAFT_STAGING"
else
    echo "==> Minecraft staging not found, skipping (run scripts/build-minecraft-aarch64.sh first)"
fi

# The native Asahi build is produced in the Debian ARM64 VM. Once its staging
# directory has been copied back beside this script, merge it last so its EGL,
# GLES and Gallium libraries replace any software-only Mesa copies from X11.
#
# Only for a userland that is actually going to run on Apple hardware, which is
# what VINIX_WITH_ASAHI_GPU says. That Mesa is built for a real GPU and carries
# no llvmpipe at all, so its only software rasteriser is softpipe -- an OpenGL
# 3.3 ceiling where the generic build reaches 4.5. Merging it into the shared
# userland therefore downgrades software rendering for every image built from
# it, and because that happens on the mere presence of a staging directory
# rather than a commit, the day it lands nothing in git explains why an
# application needing more than 3.3 stopped working. Native Blender, which asks
# for a 4.3 core context, is how this was found.
ASAHI_STAGING="$SCRIPT_DIR/build-aarch64-asahi/staging"
if [ "${VINIX_WITH_ASAHI_GPU:-0}" = 1 ] && [ -x "$ASAHI_STAGING/usr/bin/gl-triangle-agx" ]; then
    echo "==> Integrating native Apple GPU userspace..."
    merge_staging_tree "$ASAHI_STAGING"
    install -m755 "$SCRIPT_DIR/gl-triangle/run-gl-triangle" \
        "$STAGING/usr/bin/run-gl-triangle"
    install -m755 "$SCRIPT_DIR/gl-triangle/run-gl-triangle-agx" \
        "$STAGING/usr/bin/run-gl-triangle-agx"
    install -m755 "$SCRIPT_DIR/gl-triangle/run-m1-agx-smoke" \
        "$STAGING/usr/bin/run-m1-agx-smoke"

    # Make copied library links self-contained in the initramfs. Some links
    # in the Alpine packages are absolute and otherwise resolve on the host.
    find "$STAGING/usr/lib" -type l -name '*.so*' | while IFS= read -r link; do
        target=$(readlink "$link")
        if [ "${target#/}" != "$target" ]; then
            real="$STAGING$target"
        else
            real="$(cd "$(dirname "$link")" && realpath -q "$target" 2>/dev/null || echo "$(dirname "$link")/$target")"
        fi
        if [ -f "$real" ]; then
            rm "$link"
            cp "$real" "$link"
        fi
    done
else
    echo "==> Asahi staging not found, skipping (run scripts/build-asahi-aarch64.sh in the ARM64 VM first)"
fi

if [ -x "$PYTHON_STAGING/usr/bin/python3" ]; then
    echo "==> Integrating Python 3 runtime..."
    merge_staging_tree "$PYTHON_STAGING"
else
    echo "==> Python 3 staging not found, skipping (run scripts/build-python-aarch64.sh first)"
fi

if [ -x "$RUBY_STAGING/usr/bin/ruby" ]; then
    echo "==> Integrating Ruby runtime..."
    merge_staging_tree "$RUBY_STAGING"
else
    echo "==> Ruby staging not found, skipping (run scripts/build-ruby-aarch64.sh first)"
fi

if [ -x "$GO_STAGING/usr/bin/go" ] || [ -x "$GO_STAGING/usr/lib/go/bin/go" ]; then
    echo "==> Integrating Go toolchain..."
    merge_staging_tree "$GO_STAGING"
else
    echo "==> Go staging not found, skipping (run scripts/build-go-aarch64.sh first)"
fi

if [ -x "$JAVA_STAGING/usr/bin/java" ] && [ -x "$JAVA_STAGING/usr/bin/javac" ]; then
    echo "==> Integrating OpenJDK runtime and toolchain..."
    merge_staging_tree "$JAVA_STAGING"
else
    echo "==> OpenJDK staging not found, skipping (run scripts/build-java-aarch64.sh first)"
fi

if [ -x "$NETWORK_TOOLS_STAGING/usr/bin/curl" ]; then
    echo "==> Integrating network developer tools..."
    merge_staging_tree "$NETWORK_TOOLS_STAGING"
else
    echo "==> Network tools staging not found, skipping (run scripts/build-network-tools-aarch64.sh first)"
fi

if [ -x "$DEVELOPER_TOOLS_STAGING/usr/bin/cmake" ]; then
    echo "==> Integrating native developer tools..."
    merge_staging_tree "$DEVELOPER_TOOLS_STAGING"
else
    echo "==> Developer tools staging not found, skipping (run scripts/build-developer-tools-aarch64.sh first)"
fi

if [ -x "$VLANG_STAGING/usr/lib/vlang/v" ]; then
    echo "==> Integrating the native V compiler..."
    merge_staging_tree "$VLANG_STAGING"
else
    echo "==> V staging not found, skipping (run scripts/build-v-aarch64.sh first)"
fi

if [ -x "$CLAUDE_STAGING/usr/bin/claude" ]; then
    echo "==> Integrating Claude Code CLI runtime..."
    merge_staging_tree "$CLAUDE_STAGING"
else
    echo "==> Claude Code staging not found, skipping (run scripts/build-claude-aarch64.sh first)"
fi

if [ -x "$X86_TRANSLATION_STAGING/usr/bin/qemu-x86_64" ]; then
    echo "==> Integrating x86-64 translation layer..."
    merge_staging_tree "$X86_TRANSLATION_STAGING"

    # Office populates a disposable web cache with names that exceed ustar's
    # pathname fields. Its VSTA design-time metadata also contains one path
    # whose prefix cannot be represented in ustar. Neither is used at runtime,
    # and the kernel accepts ustar rather than pax/GNU extension records.
    office_web_cache="$STAGING/root/.wine-word2013-x86_64/drive_c/users/root/AppData/Local/Microsoft/Office/15.0/WebServiceCache"
    office_vsta_metadata="$STAGING/root/.wine-word2013-x86_64/drive_c/Program Files (x86)/Common Files/Microsoft Shared/VSTA/AppInfoDocument/Microsoft.VisualStudio.Tools.Office.AppInfoDocument/Microsoft.VisualStudio.Tools.Office.AppInfoDocument.v9.0.dll"
    if [ -d "$office_web_cache" ]; then
        rm -rf "$office_web_cache"
    fi
    if [ -f "$office_vsta_metadata" ]; then
        rm -f "$office_vsta_metadata"
    fi
else
    echo "==> x86-64 translation staging not found, skipping (run scripts/build-x86-translation-aarch64.sh first)"
fi
else
    echo "==> Skipping optional runtime overlays (VINIX_ALPINE_BASE_ONLY=1)"
fi

echo "==> Packaging initramfs..."
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/stage-codex.v" \
    aarch64 "$STAGING" "${VINIX_CODEX_BUILD_DIR:-$SCRIPT_DIR/build-aarch64-codex}"
echo "==> Installing Vinix's optimized musl allocator..."
"$SCRIPT_DIR/build-support/musl/stage" --arch aarch64 --staging "$STAGING"
"$SCRIPT_DIR/build-support/security-tools/stage" --arch aarch64 --staging "$STAGING"
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/storage-tools/stage.v" --arch aarch64 --staging "$STAGING"
"$SCRIPT_DIR/build-support/stage-uname.sh" "$STAGING"

mkdir -p "$(dirname "$INITRAMFS")"
cd "$STAGING"
# Write beside the published image and rename only once tar has finished.
# deploy/push can run while this build is in progress; writing INITRAMFS
# directly lets rsync observe a truncated tar and abort mid-transfer.
INITRAMFS_TMP="$(mktemp "$(dirname "$INITRAMFS")/.initramfs.tar.XXXXXX")"
if ! COPYFILE_DISABLE=1 tar --format=ustar -cf "$INITRAMFS_TMP" .; then
    rm -f "$INITRAMFS_TMP"
    exit 1
fi
mv -f "$INITRAMFS_TMP" "$INITRAMFS"
echo "    initramfs: $(du -h "$INITRAMFS" | cut -f1)"
echo ""
echo "=== Build complete ==="
echo "Initramfs: $INITRAMFS"
echo "Busybox applets: $(find "$STAGING" -type l | wc -l | tr -d ' ')"
echo ""
echo "To boot: ./scripts/run-aarch64.sh"
