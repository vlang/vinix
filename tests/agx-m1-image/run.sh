#!/bin/bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
checker="$repo/build-support/check-m1-gpu-image.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/vinix-m1-image-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT
root="$work/root"

mkdir -p "$root/lib" "$root/usr/bin" "$root/usr/lib/dri" \
    "$root/usr/share/examples/gl-triangle" "$root/usr/share/vinix" \
    "$root/usr/lib/firefox-esr"
for path in \
    lib/ld-musl-aarch64.so.1 \
    usr/bin/gl-triangle-agx \
    usr/bin/run-gl-triangle-agx \
    usr/bin/run-m1-agx-smoke \
    usr/lib/dri/libdril_dri.so \
    usr/lib/libEGL.so.1 \
    usr/lib/libGLESv2.so.2 \
    usr/lib/libgbm.so.1 \
    usr/lib/libvinix-agx-fault.so \
    usr/lib/libgallium-25.0.5.so \
    usr/share/examples/gl-triangle/egl_triangle.c; do
    : > "$root/$path"
done
ln -s libdril_dri.so "$root/usr/lib/dri/asahi_dri.so"
printf '%s\n' \
    'mesa=25.0.5 drivers=asahi,virgl,softpipe platforms=x11,surfaceless gbm=enabled' \
    > "$root/usr/share/vinix/asahi-x11-egl"
tar --format=ustar -cf "$work/gpu.tar" -C "$root" .
"$checker" --triangle-source \
    "$root/usr/share/examples/gl-triangle/egl_triangle.c" "$work/gpu.tar"

# The maintained V module must identify exactly the generated C shipped in
# the image; a change to V is stale even when its public C ABI is unchanged.
"$repo/gl-triangle/compile-v" \
    "$root/usr/share/examples/gl-triangle/egl_triangle.c" --arch arm64
tar --format=ustar -cf "$work/v-gpu.tar" -C "$root" .
"$checker" --triangle-source "$repo/gl-triangle/eglcore/core.v" "$work/v-gpu.tar"
cp "$repo/gl-triangle/eglcore/core.v" "$work/changed-core.v"
printf '\n// Different maintained source revision.\n' >> "$work/changed-core.v"
if "$checker" --triangle-source "$work/changed-core.v" "$work/v-gpu.tar" \
    >/dev/null 2>&1; then
    echo "M1 image test: checker accepted stale generated V source" >&2
    exit 1
fi

# A desktop image needs the gfx desktop, the one with Mesa and the GPU check, not
# Firefox or X11, which are installed on demand. vinix-desktop-gpu must be gone.
: > "$root/usr/bin/vinix-desktop"
: > "$root/usr/bin/vinix-desktop-mesa"
: > "$root/usr/bin/gl-show-frame"
: > "$root/usr/bin/gpucheck"
mkdir -p "$root/usr/share/vinix/actions"
: > "$root/usr/share/vinix/actions/gpu-check"
tar --format=ustar -cf "$work/no-gfx-check.tar" -C "$root" .
if "$checker" --desktop "$work/no-gfx-check.tar" >/dev/null 2>&1; then
    echo "M1 image test: checker accepted a desktop image without gfx-agxcheck" >&2
    exit 1
fi
: > "$root/usr/bin/gfx-agxcheck"
: > "$root/usr/bin/gfx-gpucheck"
: > "$root/usr/bin/gfx-gpucheck-mesa"
tar --format=ustar -cf "$work/desktop.tar" -C "$root" .
"$checker" --desktop "$work/desktop.tar" | grep -q '(desktop, Mesa'
rm "$root/usr/bin/vinix-desktop-mesa"
tar --format=ustar -cf "$work/no-mesa-desktop.tar" -C "$root" .
if "$checker" --desktop "$work/no-mesa-desktop.tar" >/dev/null 2>&1; then
    echo "M1 image test: checker accepted a desktop image without vinix-desktop-mesa" >&2
    exit 1
fi
: > "$root/usr/bin/vinix-desktop-mesa"
: > "$root/usr/bin/vinix-desktop-gpu"
tar --format=ustar -cf "$work/stale-desktop.tar" -C "$root" .
if "$checker" --desktop "$work/stale-desktop.tar" >/dev/null 2>&1; then
    echo "M1 image test: checker accepted an image with vinix-desktop-gpu" >&2
    exit 1
fi
rm "$root/usr/bin/vinix-desktop-gpu"

printf '%s\n' 'stale source' > "$work/expected-triangle.c"
if "$checker" --triangle-source "$work/expected-triangle.c" \
    "$work/gpu.tar" >/dev/null 2>&1; then
    echo "M1 image test: checker accepted stale in-image triangle source" >&2
    exit 1
fi

mv "$root/usr/lib/libgallium-25.0.5.so" "$work/libgallium.saved"
tar --format=ustar -cf "$work/missing.tar" -C "$root" .
if "$checker" "$work/missing.tar" >/dev/null 2>&1; then
    echo "M1 image test: checker accepted an image without libgallium" >&2
    exit 1
fi
mv "$work/libgallium.saved" "$root/usr/lib/libgallium-25.0.5.so"

printf '%s\n' \
    'mesa=25.0.5 drivers=virgl,softpipe platforms=x11,surfaceless gbm=enabled' \
    > "$root/usr/share/vinix/asahi-x11-egl"
tar --format=ustar -cf "$work/wrong-driver.tar" -C "$root" .
if "$checker" "$work/wrong-driver.tar" >/dev/null 2>&1; then
    echo "M1 image test: checker accepted a non-Asahi Mesa marker" >&2
    exit 1
fi

# Omarchy's Mesa: the marker names its source and release, and Honeykrisp,
# the Vulkan loader and the ICD file that joins them must be there.
mv "$root/usr/lib/libgallium-25.0.5.so" "$root/usr/lib/libgallium-26.3.0-devel.so"
mkdir -p "$root/usr/share/vulkan/icd.d"
for path in usr/lib/libvulkan_asahi.so usr/lib/libvulkan.so.1 \
    usr/share/vulkan/icd.d/asahi_icd.aarch64.json; do
    : > "$root/$path"
done
printf '%s\n' \
    'mesa=26.3.0-devel source=omacom/mesa@b7b03c5b3b8abe1e040d6056dc62c01b02d3639c drivers=asahi,virgl,softpipe vulkan=asahi platforms=x11,surfaceless gbm=enabled glx=dri' \
    > "$root/usr/share/vinix/asahi-x11-egl"
tar --format=ustar -cf "$work/omarchy.tar" -C "$root" .
"$checker" "$work/omarchy.tar" | grep -q 'Mesa 26.3.0-devel Asahi'

rm "$root/usr/lib/libvulkan_asahi.so"
tar --format=ustar -cf "$work/no-honeykrisp.tar" -C "$root" .
if "$checker" "$work/no-honeykrisp.tar" >/dev/null 2>&1; then
    echo "M1 image test: checker accepted Omarchy's Mesa without Honeykrisp" >&2
    exit 1
fi
: > "$root/usr/lib/libvulkan_asahi.so"

mv "$root/usr/lib/libgallium-26.3.0-devel.so" "$root/usr/lib/libgallium-25.0.5.so"
tar --format=ustar -cf "$work/other-gallium.tar" -C "$root" .
if "$checker" "$work/other-gallium.tar" >/dev/null 2>&1; then
    echo "M1 image test: checker accepted a Gallium library of another release" >&2
    exit 1
fi

echo "M1 GPU image preflight tests: PASS"
