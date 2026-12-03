#!/bin/bash
# Build the native Vinix desktop for amd64 and assemble a dedicated boot ISO.
#
# The desktop uses the base image's optimized musl allocator; normal commands
# and GCC come from official Alpine packages.
#
# The image carries the same package layers as the arm64 desktop; build them
# first with ./scripts/build-x11-amd64.sh and ./scripts/build-network-tools-amd64.sh,
# and for the options below ./scripts/build-python-amd64.sh and
# ./scripts/build-v-amd64.sh.
#
# Usage: ./scripts/build-desktop-amd64.sh [--no-iso|--no-initramfs] [--with-firefox] [--with-x11]
#            [--with-python] [--with-v] [--with-oh-my-zsh] [--with-vendetta]
#
#   --no-initramfs build the desktop and its services only. Use the existing
#                   development sysroot at VINIX_AMD64_SYSROOT.
#   --with-firefox  also stage Firefox and its GTK/media runtime from
#                   ./scripts/build-firefox-amd64.sh; otherwise the first-run
#                   app page offers the browser through pkg (implies --with-x11)
#   --with-x11      keep X11 in the image; otherwise pkg installs it with the
#                   first graphical application. VINIX_AMD64_X11_BUNDLE=FILE.tar.gz
#                   writes the bundle it installs.
#   --with-python   stage Python 3; otherwise `pkg install python3` adds it
#   --with-v        stage the V compiler with TCC, and the desktop's sources
#                   for rebuilding it in the guest
#   --with-oh-my-zsh  keep Oh My Zsh for root's shell; otherwise root's
#                   .zshrc is build-support/zshrc
#   --with-vendetta build Vendetta with the native Vinix window backend
# SOURCE_DATE_EPOCH sets the desktop's embedded build time.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${VINIX_AMD64_DESKTOP_BUILD_DIR:-$SCRIPT_DIR/build-amd64-desktop}"
USERLAND_DIR="${VINIX_AMD64_USERLAND_BUILD_DIR:-$SCRIPT_DIR/build-amd64-userland}"
SYSROOT="${VINIX_AMD64_SYSROOT:-$USERLAND_DIR/staging}"
KERNEL_BUILD_DIR="${VINIX_AMD64_BUILD_DIR:-$SCRIPT_DIR/build-amd64-kernel}"
OUTPUT_ISO="${VINIX_AMD64_DESKTOP_ISO:-$SCRIPT_DIR/vinix-desktop-amd64.iso}"
MAKE_ISO=1
MAKE_INITRAMFS=1
WITH_FIREFOX=0
WITH_X11=0
WITH_PYTHON=0
WITH_V=0
WITH_OH_MY_ZSH=0
WITH_VENDETTA=0
X11_BUNDLE="${VINIX_AMD64_X11_BUNDLE:-}"

for arg in "$@"; do
    case "$arg" in
        --no-iso) MAKE_ISO=0 ;;
        --no-initramfs) MAKE_INITRAMFS=0 ;;
        --with-firefox) WITH_FIREFOX=1; WITH_X11=1 ;;
        --with-x11) WITH_X11=1 ;;
        --with-python) WITH_PYTHON=1 ;;
        --with-v) WITH_V=1 ;;
        --with-oh-my-zsh) WITH_OH_MY_ZSH=1 ;;
        --with-vendetta) WITH_VENDETTA=1 ;;
        --help|-h)
            sed -n '2,/^set -/s/^# \{0,1\}//p' "$0"
            exit 0
            ;;
        *)
            echo "ERROR: unknown option: $arg" >&2
            exit 1
            ;;
    esac
done

V="${V:-}"
. "$SCRIPT_DIR/build-support/find-v.sh"

DESKTOP_BUILD_EPOCH=""
DESKTOP_C_FLAGS=(-D_GNU_SOURCE)
if [ "${SOURCE_DATE_EPOCH+x}" = x ]; then
    DESKTOP_BUILD_EPOCH="$(env -u SOURCE_DATE_EPOCH "$SCRIPT_DIR/build-support/run-v-tool.sh" \
        "$SCRIPT_DIR/build-support/desktop-build-epoch.v" "$SOURCE_DATE_EPOCH")"
    DESKTOP_C_FLAGS+=("-ffile-prefix-map=$SCRIPT_DIR=/usr/src/vinix"
        "-ffile-prefix-map=$BUILD_DIR=/usr/src/vinix/build")
fi

if [ -n "${VINIX_UI2_SOURCE:-}" ]; then
    UI2_SOURCE="$VINIX_UI2_SOURCE"
elif [ -f "$SCRIPT_DIR/../ui2/v.mod" ]; then
    # A sibling development checkout is the source requested by local Vinix
    # work; packaged/CI builds retain the conventional third_party fallback.
    UI2_SOURCE="$SCRIPT_DIR/../ui2"
else
    UI2_SOURCE="$SCRIPT_DIR/third_party/ui2"
fi

# pkg with apk, curl and git. X.org with Mesa and LLVM, Firefox with its GTK
# and media runtime, Python, and V with TCC only on request.
X11_STAGING="${VINIX_AMD64_X11_STAGING:-$SCRIPT_DIR/build-amd64-x11/staging}"
FIREFOX_STAGING="${VINIX_AMD64_FIREFOX_STAGING:-$SCRIPT_DIR/build-amd64-firefox/staging}"
NETWORK_TOOLS_STAGING="${VINIX_AMD64_NETWORK_TOOLS_STAGING:-$SCRIPT_DIR/build-amd64-network-tools/staging}"
PYTHON_STAGING="${VINIX_AMD64_PYTHON_STAGING:-$SCRIPT_DIR/build-amd64-python/staging}"
VLANG_STAGING="${VINIX_AMD64_VLANG_STAGING:-$SCRIPT_DIR/build-amd64-v/staging}"
LAYERS=("$NETWORK_TOOLS_STAGING:scripts/build-network-tools-amd64.sh")
if [ "$WITH_PYTHON" -eq 1 ]; then
    LAYERS+=("$PYTHON_STAGING:scripts/build-python-amd64.sh")
fi
if [ "$WITH_V" -eq 1 ]; then
    LAYERS+=("$VLANG_STAGING:scripts/build-v-amd64.sh")
fi
# X11 serves only the Linux applications the desktop hosts on Xvfb; native
# applications, and OpenGL through a GPU driver's EGL, do without it.
if [ "$WITH_X11" -eq 1 ] || [ -n "$X11_BUNDLE" ]; then
    LAYERS+=("$X11_STAGING:scripts/build-x11-amd64.sh")
fi
if [ "$WITH_FIREFOX" -eq 1 ]; then
    LAYERS+=("$FIREFOX_STAGING:scripts/build-firefox-amd64.sh")
fi
if [ "$MAKE_INITRAMFS" -eq 1 ]; then
    for layer in "${LAYERS[@]}"; do
        if [ ! -d "${layer%%:*}/usr" ]; then
            echo "ERROR: missing package layer ${layer%%:*}; run ./${layer##*:} first" >&2
            exit 1
        fi
    done
    if [ ! -x "$NETWORK_TOOLS_STAGING/bin/ping" ] ||
       [ ! -x "$NETWORK_TOOLS_STAGING/usr/sbin/sshd" ] ||
       [ ! -x "$NETWORK_TOOLS_STAGING/usr/lib/ssh/sshd-session.pam" ] ||
       [ ! -s "$NETWORK_TOOLS_STAGING/etc/pam.d/vinix-sshd" ]; then
        echo "ERROR: network tools need ping and the PAM-enabled OpenSSH server; run ./scripts/build-network-tools-amd64.sh first" >&2
        exit 1
    fi
fi

case "$BUILD_DIR" in
    ''|/|"$SCRIPT_DIR")
        echo "ERROR: refusing unsafe desktop build directory: $BUILD_DIR" >&2
        exit 1
        ;;
esac

CLANG="${VINIX_AMD64_CLANG:-}"
LLVM_STRIP="${VINIX_AMD64_STRIP:-}"
for llvm_prefix in /opt/homebrew/opt/llvm/bin /usr/local/opt/llvm/bin; do
    if [ -z "$CLANG" ] && [ -x "$llvm_prefix/clang" ]; then
        CLANG="$llvm_prefix/clang"
    fi
    if [ -z "$LLVM_STRIP" ] && [ -x "$llvm_prefix/llvm-strip" ]; then
        LLVM_STRIP="$llvm_prefix/llvm-strip"
    fi
done
CLANG="${CLANG:-$(command -v clang || true)}"
LLVM_STRIP="${LLVM_STRIP:-$(command -v llvm-strip || command -v strip || true)}"
if [ -z "$CLANG" ] || [ -z "$LLVM_STRIP" ] || ! command -v ld.lld >/dev/null 2>&1; then
    echo "ERROR: clang, ld.lld, and llvm-strip (or strip) are required." >&2
    exit 1
fi
if [ ! -f "$UI2_SOURCE/v.mod" ]; then
    echo "ERROR: ui2 not found at $UI2_SOURCE. Clone it at third_party/ui2:" >&2
    echo "    git clone https://github.com/vlang/ui2 third_party/ui2" >&2
    exit 1
fi
if [ ! -f "$UI2_SOURCE/ui/vml_compiled.v" ] || \
   [ ! -f "$UI2_SOURCE/examples/calculator/calculator.vml" ]; then
    echo "ERROR: this ui2 checkout has no compile-time VML support; update it." >&2
    exit 1
fi

if [ "$MAKE_INITRAMFS" -eq 1 ]; then
    echo "==> Staging Alpine's prebuilt amd64 userland and toolchain..."
    VINIX_AMD64_USERLAND_BUILD_DIR="$USERLAND_DIR" VINIX_ALPINE_DEVTOOLS=1 \
        "$SCRIPT_DIR/scripts/build-userland-amd64.sh"
fi
# Existing/custom sysroots must use the optimized allocator for the static desktop.
"$SCRIPT_DIR/build-support/musl/stage" --arch x86_64 --staging "$SYSROOT"
if [ ! -f "$SYSROOT/usr/lib/libc.a" ] || [ ! -d "$SYSROOT/usr/include" ]; then
    echo "ERROR: Alpine development sysroot is incomplete: $SYSROOT" >&2
    exit 1
fi
GCCLIB="$(find "$SYSROOT/usr/lib/gcc/x86_64-alpine-linux-musl" \
    -mindepth 1 -maxdepth 1 -type d 2>/dev/null | LC_ALL=C sort | tail -n1)"
if [ -z "$GCCLIB" ] || [ ! -f "$GCCLIB/libgcc.a" ]; then
    echo "ERROR: Alpine GCC runtime not found below $SYSROOT/usr/lib/gcc" >&2
    exit 1
fi

mkdir -p "$BUILD_DIR"
UI2_MODULES="$BUILD_DIR/vmodules"
"$SCRIPT_DIR/desktop/tools/stage_ui2" \
    "$UI2_MODULES/ui2" "$UI2_SOURCE" \
    "$SCRIPT_DIR/desktop/tools/ui2_headless_bounds.v"

echo "==> Staging desktop sources..."
APP_SRC="$BUILD_DIR/app-src"
"$SCRIPT_DIR/desktop/tools/stage_app" "$APP_SRC" "$SCRIPT_DIR/desktop" \
    "$UI2_SOURCE/examples/calculator"

"$SCRIPT_DIR/build-support/compile-v-module" \
    "$SCRIPT_DIR/desktop/execinfocore" "$BUILD_DIR/execinfo.c" --arch amd64 \
    --header "$BUILD_DIR/execinfo_compat.h"
rm -f "$APP_SRC/gpu_present.h"
"$SCRIPT_DIR/build-support/compile-v-module" \
    "$SCRIPT_DIR/desktop/gpucore" "$BUILD_DIR/gpu-present-soft.c" --arch amd64 \
    --header "$APP_SRC/gpu_present.h"
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/stage-v-runtime.v" "$BUILD_DIR/v-runtime"

echo "==> Translating the amd64 desktop to C..."
if [ -n "$DESKTOP_BUILD_EPOCH" ]; then
    BUILD_TIME_FLAG="vinix_build_epoch=$DESKTOP_BUILD_EPOCH"
else
    BUILD_TIME_FLAG="vinix_build_stamp=${VINIX_BUILD_STAMP:-$(date '+%m-%d %H:%M')}"
fi
"$V" -no-memory-limit -os linux -arch x64 \
    -gc none -d glibc -manualfree -enable-globals -prod \
    -d ui2_headless \
    -d "$BUILD_TIME_FLAG" \
    -path "@vlib|$UI2_MODULES|@vmodules|$SCRIPT_DIR|$SCRIPT_DIR/third_party|$SCRIPT_DIR/tools/accounts" \
    -o "$BUILD_DIR/desktop.c" "$APP_SRC"

echo "==> Compiling for x86_64-linux-musl..."
"$CLANG" --target=x86_64-linux-musl -static -nostdinc -nostdlib \
    -isystem "$GCCLIB/include" -isystem "$SYSROOT/usr/include" \
    -I "$APP_SRC" -I "$BUILD_DIR/v-runtime" \
    "${DESKTOP_C_FLAGS[@]}" -O2 -fno-stack-protector -w \
    "$SYSROOT/usr/lib/crt1.o" "$SYSROOT/usr/lib/crti.o" "$GCCLIB/crtbeginT.o" \
    "$BUILD_DIR/desktop.c" "$BUILD_DIR/execinfo.c" "$BUILD_DIR/gpu-present-soft.c" \
    "$BUILD_DIR/v-runtime/segfault_handler_nix.c" \
    "$BUILD_DIR/v-runtime/execute_capture_nix.c" \
    "$BUILD_DIR/v-runtime/fontstash_impl.c" \
    -L"$SYSROOT/usr/lib" -L"$GCCLIB" -lgcc_eh -lc -lgcc -lm \
    "$GCCLIB/crtend.o" "$SYSROOT/usr/lib/crtn.o" \
    -fuse-ld=lld -o "$BUILD_DIR/vinix-desktop"
"$LLVM_STRIP" "$BUILD_DIR/vinix-desktop"

VFLAGS="${VFLAGS:-} -nocache" V="$V" "$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/desktop/tools/build-services.v" \
    --arch=amd64 --sysroot="$SYSROOT" --output="$BUILD_DIR/services"

if [ "$MAKE_INITRAMFS" -eq 0 ]; then
    exit 0
fi

echo "==> Staging the amd64 desktop initramfs..."
STAGING="$BUILD_DIR/initramfs-root"
rm -rf "$STAGING"
mkdir -p "$STAGING"
cp -a "$SYSROOT/." "$STAGING/"
if [ "$SYSROOT" != "$USERLAND_DIR/staging" ]; then
    "$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/stage-codex.v" \
        x86_64 "$STAGING" "${VINIX_CODEX_BUILD_DIR:-$USERLAND_DIR/codex}"
fi

# macOS cp follows an existing destination symlink and cannot replace a
# read-only file in place, so unlink what a layer is about to replace.
merge_staging_tree() {
    local overlay="$1" source relative destination
    while IFS= read -r -d '' source; do
        relative="${source#"$overlay/"}"
        destination="$STAGING/$relative"
        if [ ! -d "$source" ] && { [ -e "$destination" ] || [ -L "$destination" ]; }; then
            rm -f "$destination"
        fi
    done < <(find "$overlay" -mindepth 1 -print0)
    cp -a "$overlay/." "$STAGING/"
}
# Firefox goes between X11 and the package tools, as on arm64.
MERGE=()
if [ "$WITH_X11" -eq 1 ]; then
    MERGE+=("$X11_STAGING")
fi
if [ "$WITH_FIREFOX" -eq 1 ]; then
    MERGE+=("$FIREFOX_STAGING")
fi
MERGE+=("$NETWORK_TOOLS_STAGING")
if [ "$WITH_PYTHON" -eq 1 ]; then
    MERGE+=("$PYTHON_STAGING")
fi
if [ "$WITH_V" -eq 1 ]; then
    MERGE+=("$VLANG_STAGING")
fi
for layer in "${MERGE[@]}"; do
    echo "    merging $layer"
    merge_staging_tree "$layer"
done
rm -f "$STAGING/.PKGINFO" "$STAGING/.INSTALL" "$STAGING"/.SIGN.* \
    "$STAGING"/.pre-* "$STAGING"/.post-* "$STAGING"/.trigger*
# What the image leaves out of the layers above, as the arm64 compact image
# does: Vim (vi is BusyBox's); GCC's C++ and link-time-optimisation compilers
# with the C++ headers and static libraries (C and its LTO linker plugin stay);
# V's own test suites; and Mesa libraries nothing here can load, since they
# need the Mesa 24.2 Gallium and LLVM 19 that the X11 layer leaves out.
echo "    trimming Vim, C++ compilers, V tests and unloadable Mesa libraries"
for vim_link in ex rvim view vimdiff rvimdiff vimtutor; do
    if [ "$(readlink "$STAGING/usr/bin/$vim_link" 2>/dev/null)" = vim ]; then
        rm -f "$STAGING/usr/bin/$vim_link"
    fi
done
rm -rf "$STAGING/usr/bin/vim" "$STAGING/usr/share/vim" "$STAGING/etc/vim"
rm -f "$STAGING/usr/bin/lto-dump" "$STAGING/usr/bin/g++" "$STAGING/usr/bin/c++" \
    "$STAGING/usr/bin/x86_64-alpine-linux-musl-g++" "$STAGING/usr/bin/x86_64-alpine-linux-musl-c++" \
    "$STAGING"/usr/libexec/gcc/*/*/cc1plus "$STAGING"/usr/libexec/gcc/*/*/lto1 \
    "$STAGING"/usr/libexec/gcc/*/*/lto-wrapper \
    "$STAGING/usr/lib/libstdc++.a" "$STAGING/usr/lib/libsupc++.a"
rm -rf "$STAGING/usr/include/c++"
if [ "$WITH_V" -eq 1 ]; then
    find "$STAGING/usr/lib/vlang" -type d \( -name tests -o -name slow_tests -o -name testdata \) \
        -prune -exec rm -rf {} +
    find "$STAGING/usr/lib/vlang" -type f \( -name '*_test.v' -o -name '*_test.*.v' \) -delete
fi
rm -f "$STAGING"/usr/lib/libOSMesa.so* "$STAGING"/usr/lib/libGLU.so* \
    "$STAGING"/usr/lib/libxatracker.so*
# The userland installs Oh My Zsh for root (build-support/stage-oh-my-zsh.sh).
if [ "$WITH_OH_MY_ZSH" -eq 0 ]; then
    rm -rf "$STAGING/root/.oh-my-zsh" "$STAGING/root/zsh-smoke.sh"
    install -m644 "$SCRIPT_DIR/build-support/zshrc" "$STAGING/root/.zshrc"
fi
mkdir -p "$STAGING/usr/bin" "$STAGING/usr/share/vinix/wallpapers" \
    "$STAGING/usr/share/vinix/icons" "$STAGING/run"
install -m755 "$BUILD_DIR/vinix-desktop" "$STAGING/usr/bin/vinix-desktop"
VFLAGS="${VFLAGS:-} -nocache" "$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/desktop/tools/build-services.v" \
    --install-only --output="$BUILD_DIR/services" --staging="$STAGING"
rm -f "$STAGING/usr/bin"/vinix-ui2-*
install -m644 "$SCRIPT_DIR/desktop/assets/chromium.qoi" \
    "$STAGING/usr/share/vinix/icons/chromium.qoi"
install -m644 "$SCRIPT_DIR/desktop/assets/firefox.qoi" \
    "$STAGING/usr/share/vinix/icons/firefox.qoi"
install -m644 "$SCRIPT_DIR/desktop/assets/blender.qoi" \
    "$STAGING/usr/share/vinix/icons/blender.qoi"
install -m644 "$SCRIPT_DIR/desktop/assets/minecraft.qoi" \
    "$STAGING/usr/share/vinix/icons/minecraft.qoi"
for app_icon in terminal settings activity calculator disk_usage editor files clock calendar capture doom steam; do
    install -m644 "$SCRIPT_DIR/desktop/assets/${app_icon}.qoi" \
        "$STAGING/usr/share/vinix/icons/${app_icon}.qoi"
done
install -m755 "$SCRIPT_DIR/build-support/vinix-desktop-reload" \
    "$STAGING/usr/bin/vinix-desktop-reload"
# The launchers and settings the desktop's X11 apps and pkg expect, as on arm64.
# Refresh security utilities when using an existing or custom userland root.
"$SCRIPT_DIR/build-support/security-tools/stage" --arch x86_64 --staging "$STAGING"
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/storage-tools/stage.v" --arch x86_64 --staging "$STAGING"
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/ath10k/stage.v" "$SYSROOT" "$STAGING"
"$SCRIPT_DIR/build-support/stage-uname.sh" "$STAGING"
install -m755 "$SCRIPT_DIR/build-support/vinix-pkg" "$STAGING/usr/bin/pkg"
if [ "$WITH_X11" -eq 1 ]; then
    install -m755 "$SCRIPT_DIR/build-support/xorg-server/startx" "$STAGING/usr/bin/startx"
fi
install -m755 "$SCRIPT_DIR/build-support/firefox/run-firefox" "$STAGING/usr/bin/run-firefox"
install -m755 "$SCRIPT_DIR/build-support/chromium/run-chromium" "$STAGING/usr/bin/run-chromium"
install -m755 "$SCRIPT_DIR/build-support/gimp/run-gimp" "$STAGING/usr/bin/run-gimp"
install -m755 "$SCRIPT_DIR/build-support/libreoffice/run-libreoffice" \
    "$STAGING/usr/bin/run-libreoffice"
mkdir -p "$STAGING/etc/firefox/policies" "$STAGING/usr/share/vinix/firefox" \
    "$STAGING/etc/chromium/policies/managed" "$STAGING/etc/gimp/2.0" \
    "$STAGING/etc/libreoffice"
install -m644 "$SCRIPT_DIR/build-support/firefox/policies.json" \
    "$STAGING/etc/firefox/policies/policies.json"
install -m644 "$SCRIPT_DIR/build-support/firefox/vinix.js" \
    "$STAGING/usr/share/vinix/firefox/vinix.js"
install -m644 "$SCRIPT_DIR/build-support/chromium/policies.json" \
    "$STAGING/etc/chromium/policies/managed/vinix.json"
install -m644 "$SCRIPT_DIR/build-support/gimp/vinix-gimprc" \
    "$STAGING/etc/gimp/2.0/vinix-gimprc"
install -m644 "$SCRIPT_DIR/build-support/gimp/vinix-sessionrc" \
    "$STAGING/etc/gimp/2.0/vinix-sessionrc"
install -m644 "$SCRIPT_DIR/build-support/libreoffice/vinix-registrymodifications.xcu" \
    "$STAGING/etc/libreoffice/vinix-registrymodifications.xcu"
install -m644 "$SCRIPT_DIR/build-support/libreoffice/welcome.fodt" \
    "$STAGING/usr/share/vinix/libreoffice-welcome.fodt"
install -m644 "$SCRIPT_DIR/tests/browsers/firefox-smoke.html" \
    "$STAGING/usr/share/vinix/firefox-smoke.html"
install -m644 "$SCRIPT_DIR/tests/browsers/chromium-smoke.html" \
    "$STAGING/usr/share/vinix/chromium-smoke.html"
"$SCRIPT_DIR/build-support/build-validation-guest" --arch x86_64 \
    --sysroot "$SYSROOT" --output "$STAGING/usr/share/vinix/x-window-check"
rm -f "$STAGING/sbin/init"
install -m755 "$SCRIPT_DIR/build-support/init-amd64/desktop-init" "$STAGING/sbin/init"
# The release this image is, for the desktop to compare with the newest one
# vinix-os.org names (build-support/vinix-version-check). scripts/deploy-iso.sh sets
# VINIX_RELEASE; any other build is a development image and does not ask.
mkdir -p "$STAGING/usr/libexec"
install -m755 "$SCRIPT_DIR/build-support/vinix-version-check" \
    "$STAGING/usr/libexec/vinix-version-check"
if [ -n "${VINIX_RELEASE:-}" ]; then
    printf '%s\n' "$VINIX_RELEASE" > "$STAGING/etc/vinix-release"
fi
# Restore the default loader after Alpine package layers have been merged.
echo "==> Installing Vinix's optimized musl allocator..."
"$SCRIPT_DIR/build-support/musl/stage" --arch x86_64 --staging "$STAGING"

optional_command_paths=()
if [ "$WITH_X11" -eq 1 ]; then
    optional_command_paths=(usr/bin/Xorg usr/bin/Xvfb usr/bin/Xvfb-glx usr/bin/startx
        usr/bin/vinix-wine-host usr/bin/vinix-xinput)
fi
if [ "$WITH_PYTHON" -eq 1 ]; then
    optional_command_paths+=(usr/bin/python3)
fi
if [ "$WITH_V" -eq 1 ]; then
    optional_command_paths+=(usr/bin/v usr/bin/tcc)
fi
for command_path in bin/zsh usr/bin/pkg sbin/apk usr/bin/codex \
    usr/bin/curl usr/bin/git ${optional_command_paths[@]+"${optional_command_paths[@]}"} \
    usr/bin/run-firefox; do
    if [ ! -x "$STAGING/$command_path" ]; then
        echo "ERROR: desktop image has no executable /$command_path" >&2
        exit 1
    fi
done
runtime_paths=()
if [ "$WITH_X11" -eq 1 ]; then
    runtime_paths+=(usr/lib/xorg/modules/dri/swrast_dri.so usr/share/fonts)
fi
if [ "$WITH_FIREFOX" -eq 1 ]; then
    runtime_paths+=(usr/lib/libgtk-3.so.0 usr/lib/libavcodec.so.60)
fi
for runtime_path in ${runtime_paths[@]+"${runtime_paths[@]}"}; do
    if [ ! -e "$STAGING/$runtime_path" ]; then
        echo "ERROR: desktop image is missing /$runtime_path" >&2
        exit 1
    fi
done
if [ "$WITH_FIREFOX" -eq 0 ] &&
   { [ -e "$STAGING/usr/lib/firefox-esr" ] || [ -e "$STAGING/usr/lib/firefox" ]; }; then
    echo "ERROR: desktop image has Firefox without --with-firefox" >&2
    exit 1
fi

# One immutable multicall image, with the same per-application process names as
# the aarch64 desktop image.
for app_name in vinix-files vinix-calculator vinix-terminal vinix-settings vinix-dota2 \
    vinix-activity vinix-editor vinix-calendar vinix-clock \
    vinix-disk-usage vinix-preview vinix-console vinix-system-information \
    vinix-archive vinix-disk-utility vinix-backup \
    vinix-notes vinix-reminders vinix-grapher vinix-color-meter vinix-dictionary \
    vinix-firefox vinix-chromium vinix-gimp vinix-libreoffice \
    vinix-minecraft vinix-wine-calculator vinix-wine-notepad vinix-wine-word2010 \
    vinix-capture; do
    ln -sf vinix-desktop "$STAGING/usr/bin/$app_name"
done

"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/witty" \
    x86_64 "$CLANG" "$SYSROOT" "$GCCLIB" "${VINIX_WITTY_CACHE:-$BUILD_DIR/witty}" "$STAGING"

"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/fusecode" \
    x86_64 "$V" "$CLANG" "$SYSROOT" "$UI2_SOURCE" \
    "${VINIX_FUSECODE_CACHE:-$BUILD_DIR/fusecode}" "$STAGING"

vox_requirement=optional
if [ "${VINIX_REQUIRE_VOX:-0}" = 1 ] ||
   { [ "$MAKE_ISO" -eq 1 ] && [ -d "${VINIX_VOX_SOURCE:-$HOME/code/vox}" ]; }; then
    vox_requirement=required
fi
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/vox/stage.v" \
    x86_64 "$STAGING" "$vox_requirement"

VINIX_UI2_SOURCE="$UI2_SOURCE" "$SCRIPT_DIR/build-support/run-v-tool.sh" \
    "$SCRIPT_DIR/desktop/tools/build-airdrop.v" amd64 "$STAGING/usr/bin/vinix-airdrop" \
    "$CLANG" "$SYSROOT" "$GCCLIB"

# Images carry no dictionary data (29 MiB); the Dictionary app says so.

echo "==> Wallpapers..."
"$SCRIPT_DIR/desktop/tools/fetch_wallpapers" "$BUILD_DIR/wallpapers" \
    --cache "$BUILD_DIR/wallpapers-cache" || true
if [ -d "$BUILD_DIR/wallpapers" ]; then
    cp "$BUILD_DIR/wallpapers"/*.vwp "$BUILD_DIR/wallpapers"/index.txt \
        "$BUILD_DIR/wallpapers"/SOURCES.txt \
        "$STAGING/usr/share/vinix/wallpapers/" 2>/dev/null || true
fi
# The desktop's sources, for the V compiler to rebuild it in the guest.
if [ "$WITH_V" -eq 1 ]; then
    mkdir -p "$STAGING/root/desktop"
    (
        # The V migration may leave no handwritten C sources to ship.
        shopt -s nullglob
        cp "$SCRIPT_DIR/desktop"/*.v "$SCRIPT_DIR/desktop"/*.c "$SCRIPT_DIR/desktop"/*.h \
            "$APP_SRC/app_icon_data.h" "$SCRIPT_DIR/desktop/README.md" \
            "$STAGING/root/desktop/"
    )
fi

# The X11 that pkg installs onto an image built without it (vinix-pkg's
# install_x11): the layer and its launcher, less every path this image already
# has, so that installing it never replaces a system file.
if [ -n "$X11_BUNDLE" ]; then
    echo "==> Building the X11 bundle $X11_BUNDLE"
    X11_ROOT="$BUILD_DIR/x11-bundle-root"
    rm -rf "$X11_ROOT"
    mkdir -p "$X11_ROOT/usr/bin"
    cp -a "$X11_STAGING/." "$X11_ROOT/"
    install -m755 "$SCRIPT_DIR/build-support/xorg-server/startx" "$X11_ROOT/usr/bin/startx"
    rm -f "$X11_ROOT"/usr/lib/libOSMesa.so* "$X11_ROOT"/usr/lib/libGLU.so* \
        "$X11_ROOT"/usr/lib/libxatracker.so*
    (cd "$X11_ROOT" && find . ! -type d) | while IFS= read -r x11_path; do
        if [ -e "$STAGING/$x11_path" ] || [ -L "$STAGING/$x11_path" ]; then
            rm -f "$X11_ROOT/$x11_path"
        fi
    done
    find "$X11_ROOT" -depth -type d -empty -delete
    if [ ! -x "$X11_ROOT/usr/bin/Xvfb" ] || [ ! -x "$X11_ROOT/usr/bin/vinix-wine-host" ]; then
        echo "ERROR: the X11 bundle has no Xvfb or vinix-wine-host" >&2
        exit 1
    fi
    mkdir -p "$(dirname "$X11_BUNDLE")"
    X11_BUNDLE_TMP="$(mktemp "$(dirname "$X11_BUNDLE")/.x11-bundle.XXXXXX")"
    COPYFILE_DISABLE=1 tar --format=ustar --uid 0 --gid 0 --uname root --gname root \
        -czf "$X11_BUNDLE_TMP" -C "$X11_ROOT" .
    mv -f "$X11_BUNDLE_TMP" "$X11_BUNDLE"
    if command -v sha256sum >/dev/null 2>&1; then
        (cd "$(dirname "$X11_BUNDLE")" && sha256sum "$(basename "$X11_BUNDLE")")
    else
        (cd "$(dirname "$X11_BUNDLE")" && shasum -a 256 "$(basename "$X11_BUNDLE")")
    fi > "$X11_BUNDLE.sha256"
    echo "    $(du -h "$X11_BUNDLE" | cut -f1) $X11_BUNDLE"
fi

INITRAMFS="$BUILD_DIR/initramfs-desktop.tar"
if [ "$WITH_VENDETTA" -eq 1 ]; then
    "$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/vendetta" \
        x86_64 "$V" "$CLANG" "$SYSROOT" \
        "${VINIX_VENDETTA_CACHE:-$BUILD_DIR/vendetta-cache}" "$STAGING"
    # One copy of identical private libraries keeps the compressed and inflated
    # initramfs within the memory budget of the plain 2 GiB QEMU boot.
    "$SCRIPT_DIR/build-support/run-v-tool.sh" \
        "$SCRIPT_DIR/build-support/share-desktop-runtime-libraries.v" "$STAGING"
fi
if [ -n "${VINIX_AMD64_NATIVE_DESKTOP_RECEIPT:-}" ]; then
    mkdir -p "$STAGING/usr/share/vinix/provenance"
    install -m644 "$VINIX_AMD64_NATIVE_DESKTOP_RECEIPT" \
        "$STAGING/usr/share/vinix/provenance/native-desktop.json"
fi
INITRAMFS_TMP="$(mktemp "$BUILD_DIR/.initramfs-desktop.tar.XXXXXX")"
trap 'rm -f "$INITRAMFS_TMP"' EXIT
tar --format=ustar -cf "$INITRAMFS_TMP" -C "$STAGING" .
mv -f "$INITRAMFS_TMP" "$INITRAMFS"
trap - EXIT
echo "    $INITRAMFS ($(wc -c < "$INITRAMFS" | tr -d ' ') bytes)"

if [ "$MAKE_ISO" -eq 0 ]; then
    exit 0
fi
VINIX_AMD64_BUILD_DIR="$KERNEL_BUILD_DIR" \
    "$SCRIPT_DIR/scripts/build-amd64.sh" --no-userland --no-iso
VINIX_AMD64_KERNEL="$KERNEL_BUILD_DIR/bin/vinix" \
VINIX_AMD64_INITRAMFS="$INITRAMFS" \
VINIX_AMD64_ISO="$OUTPUT_ISO" \
VINIX_AMD64_ISO_BUILD_DIR="$BUILD_DIR/iso" \
    "$SCRIPT_DIR/build-support/build-amd64-iso.sh"
