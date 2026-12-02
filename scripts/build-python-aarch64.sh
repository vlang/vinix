#!/bin/bash
# Stage a CPython 3 for the Vinix aarch64 (or amd64) userland.
#
# CPython is reused from Alpine. The native V smoke controller is compiled
# against the existing musl SDK. Alpine already ships a musl python3, which
# is the same libc and architecture the Vinix userland uses, so its packages
# drop straight into the initramfs. Building CPython from source in the guest
# would take hours and prove nothing extra.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# VINIX_ARCH=x86_64 stages the same layer for amd64; scripts/build-python-amd64.sh
# does that.
VINIX_ARCH="${VINIX_ARCH:-aarch64}"
case "$VINIX_ARCH" in
    aarch64) ARCH_DIR=aarch64 ;;
    x86_64) ARCH_DIR=amd64 ;;
    *) echo "ERROR: unsupported VINIX_ARCH: $VINIX_ARCH" >&2; exit 1 ;;
esac
BUILD_DIR="${VINIX_PYTHON_BUILD_DIR:-$SCRIPT_DIR/build-$ARCH_DIR-python}"
DOWNLOADS="$BUILD_DIR/downloads"
STAGING="$BUILD_DIR/staging"
RESOLVED="$BUILD_DIR/resolved-packages.txt"

ALPINE_MIRROR="${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine/v3.21}"
ALPINE_ARCH="$VINIX_ARCH"

mkdir -p "$DOWNLOADS" "$STAGING"
RESOLVED_TMP="$(mktemp "$BUILD_DIR/.python-packages.XXXXXX")"
trap 'rm -f "$RESOLVED_TMP"' EXIT
rm -f "$STAGING/usr/share/vinix/provenance/alpine-python.json"

download_apk() {
    local repo="$1" pkg="$2"
    local index_file="$DOWNLOADS/${repo}_APKINDEX"

    if [ ! -f "$index_file" ]; then
        echo "  fetching ${repo} index"
        curl -fsSL --retry 3 "${ALPINE_MIRROR}/${repo}/${ALPINE_ARCH}/APKINDEX.tar.gz" \
            | tar xz -C "$DOWNLOADS" APKINDEX || exit 1
        mv "$DOWNLOADS/APKINDEX" "$index_file" || exit 1
    fi

    local filename
    filename=$(awk -v pkg="$pkg" '
        /^P:/{name=$0; sub(/^P:/,"",name)}
        /^V:/{ver=$0; sub(/^V:/,"",ver)}
        /^$/{if(name==pkg) print name "-" ver ".apk"}
    ' "$index_file")

    if [ -z "$filename" ]; then
        echo "  WARNING: $pkg not in ${repo}, skipping"
        return 1
    fi

    local local_file="$DOWNLOADS/${filename}"
    if [ ! -f "$local_file" ]; then
        echo "  downloading ${filename}"
        if ! curl -fL --retry 3 -o "$local_file.tmp" \
            "${ALPINE_MIRROR}/${repo}/${ALPINE_ARCH}/${filename}"; then
            rm -f "$local_file.tmp"
            exit 1
        fi
        mv "$local_file.tmp" "$local_file" || exit 1
    fi

    echo "  extracting ${filename}"
    # An apk is concatenated tar streams; take the payload after the
    # signature and metadata. BSD tar's -i does not, so spell it out.
    tar --ignore-zeros -xzf "$local_file" -C "$STAGING" 2>/dev/null || true
    rm -f "$STAGING/.PKGINFO" "$STAGING/.SIGN"* "$STAGING/.trigger"* || exit 1
    printf '%s\t%s\n' "$repo" "$filename" >> "$RESOLVED_TMP" || exit 1
}

# python3 itself, then everything its extension modules dlopen or link against.
# Without these the interpreter starts but importing half the standard library
# fails, which is worse than not having it.
PKGS=(
    python3
    python3-pyc
    libffi
    libbz2
    libcrypto3
    libssl3
    expat
    xz-libs
    zlib
    sqlite-libs
    readline
    ncurses-libs
    ncurses-terminfo-base
    mpdecimal
    gdbm
)

echo "=== staging python3 for $ALPINE_ARCH ==="
for pkg in "${PKGS[@]}"; do
    download_apk main "$pkg" || download_apk community "$pkg" || true
done

mkdir -p "$STAGING/root"
"$SCRIPT_DIR/build-support/python-smoke" --arch "$VINIX_ARCH" \
    --output "$STAGING/root/python3-smoke"

# Alpine ships some libraries as absolute symlinks, which resolve on the host
# rather than in the guest. Replace them with the file they name.
find "$STAGING" -type l | while IFS= read -r link; do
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

"$SCRIPT_DIR/build-support/run-v-tool.sh" "$SCRIPT_DIR/build-support/alpine-provenance.v" \
    stage python "$STAGING" "$ALPINE_ARCH" "$ALPINE_MIRROR" "$RESOLVED_TMP" "$DOWNLOADS"
mv "$RESOLVED_TMP" "$RESOLVED"

echo
echo "staged: $(du -sh "$STAGING" | cut -f1)"
if [ -x "$STAGING/usr/bin/python3" ]; then
    echo "interpreter: $(ls -l "$STAGING"/usr/bin/python3* | head -3)"
else
    echo "WARNING: no python3 binary in the staging tree"
fi
