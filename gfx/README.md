# gfx: Vinix's graphics API

`gfx` is a small graphics API written in V, shaped like Metal: a program opens
a **device**, describes its images as **textures**, records drawing into a
**command buffer**, commits it and gets back a **fence**. It covers what a
desktop and its applications draw: rectangles, translucent rectangles, copies,
scaling and text coverage.

It exists to keep graphics cheap. Before it, the GPU-enabled Vinix desktop
linked Mesa's EGL and GLES: libEGL, libGLESv2, libgallium with the Asahi
driver and, depending on the build, LLVM, tens of megabytes mapped into the
desktop to upload a frame the CPU had already drawn, draw it as one textured
quad and read it back. `gfx` is about 1,400 lines of V with no dependencies,
needs no shader compiler, and adds a few kilobytes to a program.

```v
import gfx

mut device := gfx.open()
println(device.info.name) // "CPU", or "Apple G13G (M1)"
mut image := device.new_texture(640, 480, .xrgb8888)!
mut commands := device.new_command_buffer()
commands.fill(image, gfx.Rect{0, 0, 640, 480}, 0x202020)
commands.blend_fill(image, gfx.Rect{20, 20, 100, 50}, 0xffffff, 128)
commands.commit()!.wait()
```

## Model

| gfx | Metal | Notes |
| --- | --- | --- |
| `gfx.open()` / `Device` | `MTLCreateSystemDefaultDevice` | `VINIX_GFX=cpu` or `agx` asks for a backend; anything that cannot open falls back to the CPU, so `open` always returns a device. `device.info` names it. |
| `Texture` | `MTLTexture` (shared storage) | Always CPU-addressable: Apple GPUs and the CPU share memory. `device.new_texture` allocates; `gfx.wrap` describes the program's own memory (a mapped framebuffer, a window surface) without copying it. |
| `CommandBuffer` | `MTLCommandBuffer` + encoder | Reusable. Recording never allocates; a full buffer (64 commands) is submitted and recording carries on. |
| `commit()` → `Fence` | `commit` + `waitUntilCompleted` | `commit` fails if a command was invalid; the valid ones still ran. |
| `set_scissor` | `setScissorRect` | Limits the following commands. |

Formats are `xrgb8888` (0xXXRRGGBB in a little-endian u32, the desktop's
format and most framebuffers'), `xbgr8888` (red first in memory) and `a8`
(coverage). Colors are always given as 0xRRGGBB and converted for the
destination. `stride` counts elements, not bytes.

## Operations

Every operation is defined to the bit by the CPU executor in `cpu.v`, so a
command buffer gives the same pixels on every backend. Rectangles are clipped
to both textures and the scissor while they are recorded.

| Call | Result |
| --- | --- |
| `fill(dst, r, color)` | Every pixel of `r` is `color`. |
| `blend_fill(dst, r, color, alpha)` | `color` mixed over `r` at `alpha` (0..255) with the exact divide-by-255 approximation the desktop has always used; 255 is a fill. |
| `copy(src, from, dst, x, y)` | Pixels copied; red and blue swapped between the two 32-bit formats. Source and destination may be one texture and overlap. |
| `copy_opaque(...)` | As `copy`, clearing the unused byte, for X11 and client surfaces that leave garbage there. |
| `scale(src, from, dst, to, filter)` / `scale_opaque` | `.nearest` at any ratio (2x HiDPI expansion has its own path), or `.bilinear` with 8-bit weights and pinned edges, the desktop's window-scaling filter. |
| `mask(a8, from, dst, x, y, color, alpha)` | `color` mixed in through a coverage mask, such as a glyph atlas. |

## Backends

- **CPU** (`backend == .cpu`): complete, and the default everywhere. Loops are
  written for the C compiler to vectorise; nothing is allocated per command.
- **AGX** (`VINIX_GFX=agx`, `backend == .agx`): Apple's GPUs from the M1 (G13)
  to the M5 (G17), through the kernel's Asahi render node and nothing else. It
  identifies the GPU (`info.name`, `generation`, `variant`, `cores`), makes one
  GPU address space for the process, and allocates textures as GPU buffer
  objects that are mapped for the CPU and bound into that address space at
  `texture.gpu_address`. It uses the Asahi UAPI that both the native G13 driver
  and the fake G17 backend implement (`kernel/drm/ioctl/ioctl.v`).

  **Status:** commands still execute on the CPU, over that shared GPU memory;
  `info.gpu_execution` is false. The GPU half needs compute kernels for the
  five operations (AGX USC code and a CDM control stream per dispatch) and
  qualification on a real M1, where the kernel's AGX firmware path has not yet
  run. G17 additionally needs its firmware boot (see
  `docs/m1-agx-bringup.md` and `docs/g17-fake-backend.md`). Because every
  operation is already defined to the bit, the kernels can be checked pixel
  for pixel against `cpu.v`.

  What exists is checked against the kernel: `v run gfx/tools/agx_vm.v
  --kernel-dir K` boots `gfx/tools/agxcheck.v` as PID 1 of a QEMU machine
  with the fake G17 driver (`vinix.fake_g17=1`). It names the GPU, allocates
  textures as buffer objects, draws into them, compares every pixel with the
  CPU backend, frees them and sees the address space reused. The same
  program runs unchanged on an M1 as `agxcheck`.

Other GPUs (Intel, AMD, VirtIO) fit the same shape: a backend allocates
textures where its GPU can reach them and executes the same commands.

## Who uses it

The Vinix desktop. Its canvas (`desktop/canvas.v`, `desktop/canvas_gfx.v`)
records rectangles, image patches, glyphs and client window surfaces into one
gfx command buffer, and its framebuffer (`desktop/framebuffer.v`) presents
frames and damage with gfx copies into a texture wrapping `/dev/fb0`,
converting the layout when the display wants red first. The desktop renders the
same pixels as before, which the screenshot gallery confirms
(`desktop/tools/screenshot-gallery.sh --compare`).

## Testing and speed

```sh
v -gc none test gfx/
v -gc none -cc clang -cflags '-fsanitize=address,undefined' test gfx/
v -prod -gc none -path '@vlib|@vmodules|.' run gfx/tools/bench.v
v run gfx/tools/agx_vm.v --kernel-dir kernel   # AGX backend, fake G17 in QEMU
```

The tests check each operation against the per-pixel loops the desktop drew
with before, including clipping on every side, overlapping copies in all
directions, every nearest ratio and the bilinear edge pinning.

`gfx/tools/bench.v` on the CPU backend of an M5 Max (one core, a
2048x1536 frame, the QEMU desktop's size at 2x, machine under load):

| Operation | ms per frame |
| --- | --- |
| fill | 0.23 |
| copy | 0.29 |
| copy_opaque | 0.35 |
| blend_fill | 1.5 |
| scale 2x nearest | 0.45 |
| mask (text coverage) | 3.1 |
| scale 2x bilinear | 26 |
| one 1x1 fill and its commit | 35 ns |
