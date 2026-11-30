The EGL/GLES and GLUT triangle implementations live in `eglcore/core.v` and
`glutcore/core.v`. `gl_v.h` binds the native graphics, framebuffer and libc
ABI. The V programs retain the original fixed buffers, callback lifetimes and
explicit image allocation/free behavior.
`legacycore/core.v` preserves the separate small GLUT demo originally embedded
in the userland image builder, including its original colors and callbacks.

`gl-triangle-agx` renders off screen and hands its frame to `gl-show-frame`
(`showframe/main.v`), which opens an ordinary desktop window for it and leaves a
process behind that keeps the window until it is closed. The desktop paints over
what a program writes to `/dev/fb0`, so the frame goes there only when there is
no desktop to open a window on.

Generate an EGL build artifact with
`gl-triangle/compile-v /tmp/egl_triangle.c --arch arm64`, then
compile it against the target EGL/GLES userspace with `-std=gnu11 -fwrapv
-fno-strict-aliasing -Igl-triangle`. Use `--kind glut` for the GLUT demo.
`stage` packages the maintained V, ABI header and generated C artifacts for
guest rebuilding; generated C is not maintained source.

Run `tests/gl-triangle/run` for independent sanitizer fixtures.
`USE_TCG=1 tests/gl-triangle/run-vm --kernel-dir <isolated-kernel>
--state-dir <new-directory>` cross-builds an ARM executable, assembles the
matching local Mesa runtime and runs the original eight fake-G17 guest checks.
It requires the ARM userland and Asahi staging directories used by the build
scripts. `run-m1-agx-smoke` passes on an M1 Air
([record](../docs/m1-agx-bringup.md#render-on-the-m1-2026-11-30)); no other Apple
GPU has been tested.
