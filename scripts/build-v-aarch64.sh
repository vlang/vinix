#!/bin/bash
# Cross-build the latest V compiler for Vinix/AArch64 (or amd64, with
# VINIX_ARCH=x86_64 as scripts/build-v-amd64.sh sets it) and stage the matching vlib
# tree. The resulting layer is merged into every desktop image,
# so V programs and vinix-desktop itself can be built natively inside Vinix.
# The source is the commit the host compiler's checkout is on (find-v.sh),
# taken with git archive, so edits in progress there stay out of the layer.
# VINIX_V_COMMIT or VINIX_V_SOURCE select another one.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$SCRIPT_DIR/build-support/find-v.sh"

VINIX_ARCH="${VINIX_ARCH:-aarch64}"
TCC_ALPINE_VERSION=0.9.27_git20250619-r1
case "$VINIX_ARCH" in
    aarch64)
        ARCH_DIR=aarch64
        V_ARCH=arm64
        FILE_ARCH='ARM aarch64'
        USERLAND_DIR="${VINIX_AARCH64_USERLAND_BUILD_DIR:-$SCRIPT_DIR/build-aarch64-userland}"
        SYSROOT="${VINIX_AARCH64_SYSROOT:-$USERLAND_DIR/staging}"
        TCC_PACKAGE_SHA256=5329d1702d2a7ff39efdab46b915308d1479a37595619a9002ec4b3e35eba209
        TCC_DEV_PACKAGE_SHA256=c68f967def600a0e877ca8941354b987a67ad17695e6b962f64847dd8069fe37
        TCC_LIBS_PACKAGE_SHA256=b46e95d8dc6e643b836ea3809d964f9c0628adc621602c29d94207d99a9e1e7c
        TCC_STATIC_PACKAGE_SHA256=50e4866cb072e898643e178d78b974fc6e04e88f45f18ebfdc3bb2f11ca86c2a
        ;;
    x86_64)
        ARCH_DIR=amd64
        V_ARCH=amd64
        FILE_ARCH='x86-64'
        USERLAND_DIR="${VINIX_AMD64_USERLAND_BUILD_DIR:-$SCRIPT_DIR/build-amd64-userland}"
        SYSROOT="${VINIX_AMD64_SYSROOT:-$USERLAND_DIR/staging}"
        TCC_PACKAGE_SHA256=91be3c8254290b61c0deaf49c48e43c180a6bb9e4c88aac6bcde5e42c10c9bc5
        TCC_DEV_PACKAGE_SHA256=ac024039585653b6a3a903a60029e067ac5bba4f86472f3c0dc2360c72dfb349
        TCC_LIBS_PACKAGE_SHA256=ac5642a8707efbd721173a18b216eff5519ef766ad58b12a67777c6bb507c230
        TCC_STATIC_PACKAGE_SHA256=45db2c2096bcff86be76d61f3dcb5ae84f118a880e81cb2a3b44011980feade7
        ;;
    *)
        echo "ERROR: unsupported VINIX_ARCH: $VINIX_ARCH" >&2
        exit 1
        ;;
esac
BUILD_DIR="${VINIX_V_BUILD_DIR:-$SCRIPT_DIR/build-$ARCH_DIR-v}"
STAGING="$BUILD_DIR/staging"
DOWNLOADS="$BUILD_DIR/downloads"
LLVM_BIN="${LLVM_BIN:-/opt/homebrew/opt/llvm/bin}"
V_CHECKOUT="$(dirname "$V")"
V_COMMIT="${VINIX_V_COMMIT:-${V_COMMIT:-}}"
V_SOURCE="${VINIX_V_SOURCE:-}"
CC_SHIM="$SCRIPT_DIR/build-support/aarch64-cc-shim"
TCC_ALPINE_REPOSITORY="${VINIX_TCC_ALPINE_REPOSITORY:-https://dl-cdn.alpinelinux.org/alpine/v3.24/community/$VINIX_ARCH}"
TCC_PACKAGE="tcc-$TCC_ALPINE_VERSION.apk"
TCC_DEV_PACKAGE="tcc-dev-$TCC_ALPINE_VERSION.apk"
TCC_LIBS_PACKAGE="tcc-libs-$TCC_ALPINE_VERSION.apk"
TCC_STATIC_PACKAGE="tcc-libs-static-$TCC_ALPINE_VERSION.apk"

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

fetch_alpine_tcc_package() {
    local package="$1"
    local expected_sha256="$2"
    local archive="$DOWNLOADS/$package"
    local archive_tmp actual_sha256
    if [ ! -f "$archive" ]; then
        echo "==> Fetching Alpine TCC package $package..."
        archive_tmp="$archive.tmp.$$"
        trap 'rm -f "$archive_tmp"' EXIT
        curl -fL --retry 3 "$TCC_ALPINE_REPOSITORY/$package" -o "$archive_tmp"
        mv -f "$archive_tmp" "$archive"
        trap - EXIT
    fi
    actual_sha256="$(sha256_file "$archive")"
    if [ "$actual_sha256" != "$expected_sha256" ]; then
        echo "ERROR: Alpine TCC package checksum mismatch: $archive" >&2
        echo "Expected: $expected_sha256" >&2
        echo "Actual:   $actual_sha256" >&2
        exit 1
    fi
}

if [ ! -x "$LLVM_BIN/clang" ]; then
    host_clang="$(command -v clang || true)"
    if [ -n "$host_clang" ]; then
        LLVM_BIN="$(dirname "$host_clang")"
    fi
fi
if [ ! -x "$LLVM_BIN/clang" ] || [ ! -x "$LLVM_BIN/llvm-strip" ]; then
    echo "ERROR: LLVM clang and llvm-strip not found in $LLVM_BIN" >&2
    exit 1
fi
if [ ! -f "$SYSROOT/usr/lib/libc.a" ] || [ ! -d "$SYSROOT/usr/include" ]; then
    echo "ERROR: Alpine development sysroot is incomplete: $SYSROOT" >&2
    echo "Run ./build-userland-$ARCH_DIR.sh first." >&2
    exit 1
fi
GCCLIB="$(find "$SYSROOT/usr/lib/gcc/$VINIX_ARCH-alpine-linux-musl" \
    -mindepth 1 -maxdepth 1 -type d 2>/dev/null | LC_ALL=C sort | tail -n1)"
if [ -z "$GCCLIB" ] || [ ! -f "$GCCLIB/libgcc.a" ]; then
    echo "ERROR: Alpine GCC runtime not found below $SYSROOT/usr/lib/gcc" >&2
    exit 1
fi

mkdir -p "$BUILD_DIR" "$DOWNLOADS"
if [ -n "$V_SOURCE" ]; then
    SOURCE_DIR="$(cd "$V_SOURCE" && pwd)"
    if [ ! -f "$SOURCE_DIR/cmd/v/v.v" ] || [ ! -d "$SOURCE_DIR/vlib/builtin" ]; then
        echo "ERROR: VINIX_V_SOURCE is not a V checkout: $SOURCE_DIR" >&2
        exit 1
    fi
else
    if [ -z "$V_COMMIT" ]; then
        V_COMMIT="$(git -C "$V_CHECKOUT" rev-parse HEAD 2>/dev/null)" || {
            echo "ERROR: $V is not in a git checkout; set VINIX_V_COMMIT or VINIX_V_SOURCE" >&2
            exit 1
        }
    fi
    SOURCE_DIR="$BUILD_DIR/source-$V_COMMIT"
    if [ ! -f "$SOURCE_DIR/cmd/v/v.v" ]; then
        source_tmp="$BUILD_DIR/.source-$V_COMMIT.tmp.$$"
        rm -rf "$source_tmp"
        mkdir -p "$source_tmp"
        if git -C "$V_CHECKOUT" cat-file -e "$V_COMMIT^{commit}" 2>/dev/null; then
            echo "==> Taking V $V_COMMIT from $V_CHECKOUT..."
            git -C "$V_CHECKOUT" archive "$V_COMMIT" | tar -x -C "$source_tmp"
        else
            archive="$DOWNLOADS/v-$V_COMMIT.tar.gz"
            if [ ! -f "$archive" ]; then
                echo "==> Fetching V $V_COMMIT..."
                archive_tmp="$archive.tmp.$$"
                trap 'rm -f "$archive_tmp"' EXIT
                curl -fL --retry 3 \
                    "https://github.com/vlang/v/archive/$V_COMMIT.tar.gz" \
                    -o "$archive_tmp"
                mv -f "$archive_tmp" "$archive"
                trap - EXIT
            fi
            tar xzf "$archive" --strip-components=1 -C "$source_tmp"
        fi
        rm -rf "$SOURCE_DIR"
        mv "$source_tmp" "$SOURCE_DIR"
    fi
fi

fetch_alpine_tcc_package "$TCC_PACKAGE" "$TCC_PACKAGE_SHA256"
fetch_alpine_tcc_package "$TCC_DEV_PACKAGE" "$TCC_DEV_PACKAGE_SHA256"
fetch_alpine_tcc_package "$TCC_LIBS_PACKAGE" "$TCC_LIBS_PACKAGE_SHA256"
fetch_alpine_tcc_package "$TCC_STATIC_PACKAGE" "$TCC_STATIC_PACKAGE_SHA256"
TCC_PACKAGES=("$TCC_PACKAGE" "$TCC_DEV_PACKAGE" "$TCC_LIBS_PACKAGE" "$TCC_STATIC_PACKAGE")

echo "==> Translating V $V_COMMIT for $VINIX_ARCH-linux-musl..."
# The compiler itself uses the mature hosted Linux/musl runtime. The installed
# `v` command supplies Vinix as the default output target, so programs use the
# Vinix-specific runtime paths while this large self-hosted compiler retains the
# process and allocator behavior already exercised by the desktop build.
# -d v3_no_parallel builds the compiler without its worker threads (transform,
# markused and cgen lanes, native inputs), which stay off on Vinix until
# their threading is qualified there; the `v self` flags in v-command keep it.
"$V" -no-memory-limit -cross -os linux -arch "$V_ARCH" -musl \
    -gc none -no-parallel -d v3_no_parallel -o "$BUILD_DIR/v.c" "$SOURCE_DIR/cmd/v"

# V records @VMODROOT and @VEXEROOT, and paths under them such as the C
# runtime files it compiles in, as C string constants. A compiler copied away
# from its checkout would otherwise keep looking for vlib in the host's build
# directory. Rewrite only complete V string constants, the root and paths
# under it, so the installed compiler resolves its runtime tree beside itself.
# Current V writes them as _SL(id, "...", length); older V as {"...", n, 1}.
# The #include lines stay: they are for compiling v.c here.
relocate_v_root() {
    old_root="$1"
    [ "$old_root" = "/usr/lib/vlang" ] && return
    if ! V_RELOCATE_FROM="$old_root" V_RELOCATE_TO=/usr/lib/vlang perl -0pi -e '
        BEGIN {
            $from = quotemeta($ENV{"V_RELOCATE_FROM"});
            $to = $ENV{"V_RELOCATE_TO"};
            $to_len = length($to);
            $delta = length($to) - length($ENV{"V_RELOCATE_FROM"});
        }
        $count += s/\{"$from", \d+, 1\}/\{"$to", $to_len, 1\}/g;
        $count += s/_SL\((\w+), "$from((?:\/[^"]*)?)", (\d+)\)/"_SL($1, \"$to$2\", " . ($3 + $delta) . ")"/ge;
        END { exit($count > 0 ? 0 : 1); }
    ' "$BUILD_DIR/v.c"; then
        echo "ERROR: V did not embed its source root as expected: $old_root" >&2
        exit 1
    fi
}
relocate_v_root "$SOURCE_DIR"
physical_source_dir="$(cd "$SOURCE_DIR" && pwd -P)"
if [ "$physical_source_dir" != "$SOURCE_DIR" ]; then
    relocate_v_root "$physical_source_dir"
fi
if ! grep -Fq '{"/usr/lib/vlang", 14, 1}' "$BUILD_DIR/v.c" &&
    ! grep -Fq ', "/usr/lib/vlang", 14)' "$BUILD_DIR/v.c"; then
    echo "ERROR: failed to relocate V's embedded installation root" >&2
    exit 1
fi
for root in "$SOURCE_DIR" "$physical_source_dir"; do
    if grep -Eq "^_SL\\(\\w+, \"$root(/|\")" "$BUILD_DIR/v.c"; then
        echo "ERROR: V still names its build tree in a string constant: $root" >&2
        exit 1
    fi
done

# The compiler must be the serial build; V lists the defines it was built with.
if ! grep -Eq '^//     Turned ON custom defines: (.*,)?v3_no_parallel(,|$)' "$BUILD_DIR/v.c"; then
    echo "ERROR: the V compiler was not built with -d v3_no_parallel" >&2
    exit 1
fi

echo "==> Linking the native V compiler..."
"$LLVM_BIN/clang" --target="$VINIX_ARCH-linux-musl" -static -nostdinc -nostdlib \
    -isystem "$CC_SHIM" \
    -isystem "$GCCLIB/include" -isystem "$SYSROOT/usr/include" \
    -I "$SOURCE_DIR/thirdparty/stdatomic/nix" \
    -O2 -fno-stack-protector -w \
    "$SYSROOT/usr/lib/crt1.o" "$SYSROOT/usr/lib/crti.o" "$GCCLIB/crtbeginT.o" \
    "$BUILD_DIR/v.c" \
    -L"$SYSROOT/usr/lib" -L"$GCCLIB" -lc -lpthread -ldl -latomic -lgcc -lm \
    "$GCCLIB/crtend.o" "$SYSROOT/usr/lib/crtn.o" \
    -fuse-ld=lld -B"$LLVM_BIN" -o "$BUILD_DIR/v"
"$LLVM_BIN/llvm-strip" "$BUILD_DIR/v"

echo "==> Staging V and its standard library..."
rm -rf "$STAGING"
mkdir -p "$STAGING/usr/bin" "$STAGING/usr/lib/vlang" "$STAGING/root"
install -m755 "$BUILD_DIR/v" "$STAGING/usr/lib/vlang/v"
cp -a "$SOURCE_DIR/vlib" "$STAGING/usr/lib/vlang/vlib"
cp -a "$SOURCE_DIR/thirdparty" "$STAGING/usr/lib/vlang/thirdparty"
cp -a "$SOURCE_DIR/cmd" "$STAGING/usr/lib/vlang/cmd"
install -m644 "$SOURCE_DIR/GNUmakefile" "$STAGING/usr/lib/vlang/GNUmakefile"
install -m644 "$SOURCE_DIR/v.mod" "$STAGING/usr/lib/vlang/v.mod"
# `make` populates a V checkout with a bundled TCC for the build host. When a
# macOS checkout is supplied through VINIX_V_SOURCE that executable is Mach-O,
# not a Linux/musl program for the guest. V probes an executable bundled TCC before
# falling back to a system compiler; on Vinix the incompatible probe can enter
# the Mach-O compatibility path and never return. Replace those host-generated
# artifacts with Alpine's native TCC packages below.
rm -rf "$STAGING/usr/lib/vlang/thirdparty/tcc"
for package in "${TCC_PACKAGES[@]}"; do
    tar xzf "$DOWNLOADS/$package" -C "$STAGING"
done
rm -f "$STAGING/.PKGINFO" "$STAGING/.SIGN"*
# Alpine's TCC stddef.h declares wchar_t before including musl headers but
# does not set the guard musl uses to avoid declaring it again. This is an
# incompatible signed/unsigned redeclaration on AArch64. Keep the official
# header and apply only the missing integration guard; patch will fail if the
# packaged header changes, forcing the pin to be qualified again.
patch -d "$STAGING" -p0 < "$SCRIPT_DIR/build-support/alpine-tcc-musl.patch"
printf '%s\n' "$V_COMMIT" > "$STAGING/usr/lib/vlang/VERSION"
install -m755 "$SCRIPT_DIR/build-support/v-command" "$STAGING/usr/bin/v"
install -m644 "$SCRIPT_DIR/tests/vlang/hello.v" "$STAGING/root/v-smoke.v"
install -m755 "$SCRIPT_DIR/tests/vlang/smoke.sh" "$STAGING/root/v-smoke.sh"

if ! file "$STAGING/usr/lib/vlang/v" | grep -q "$FILE_ARCH"; then
    echo "ERROR: staged V compiler is not a $VINIX_ARCH executable" >&2
    file "$STAGING/usr/lib/vlang/v" >&2
    exit 1
fi
if [ -e "$STAGING/usr/lib/vlang/thirdparty/tcc/tcc.exe" ]; then
    echo "ERROR: host TCC leaked into the Vinix V layer" >&2
    exit 1
fi
if ! file "$STAGING/usr/bin/tcc" | grep -q "$FILE_ARCH"; then
    echo "ERROR: staged Alpine TCC is not a $VINIX_ARCH executable" >&2
    file "$STAGING/usr/bin/tcc" >&2
    exit 1
fi
if [ ! -f "$STAGING/usr/lib/libtcc.so" ] || \
   [ ! -f "$STAGING/usr/lib/tcc/include/stdatomic.h" ] || \
   [ ! -f "$STAGING/usr/lib/tcc/libtcc1.a" ] || \
   [ ! -f "$STAGING/usr/lib/vlang/cmd/v/v.v" ] || \
   [ ! -f "$STAGING/usr/lib/vlang/GNUmakefile" ] || \
   [ ! -f "$STAGING/usr/lib/vlang/v.mod" ]; then
    echo "ERROR: native TCC or V self-host sources are incomplete" >&2
    exit 1
fi

printf 'community\t%s\n' "${TCC_PACKAGES[@]}" > "$BUILD_DIR/tcc-packages"
# A custom download location may not have Alpine's mirror layout.
tcc_repository="${TCC_ALPINE_REPOSITORY%/}"
tcc_mirror=
case "$tcc_repository" in
    */community/"$VINIX_ARCH") tcc_mirror="${tcc_repository%/community/$VINIX_ARCH}" ;;
esac
"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/alpine-provenance.v" \
    stage tcc "$STAGING" "$VINIX_ARCH" "$tcc_mirror" "$BUILD_DIR/tcc-packages" "$DOWNLOADS"

echo "    compiler: $(du -h "$STAGING/usr/lib/vlang/v" | cut -f1)"
echo "    layer:    $(du -sh "$STAGING" | cut -f1)"
