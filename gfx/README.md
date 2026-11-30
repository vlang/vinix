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
quad and read it back. `gfx` is about 3,000 lines of V with no dependencies and
needs no shader compiler; its Apple GPU backend writes its own machine code and
its own command streams. Mesa is there for the GPUs it does not drive, in
programs that ask for it.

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
| `gfx.open()` / `Device` | `MTLCreateSystemDefaultDevice` | Anything that cannot open falls back to the CPU, so `open` always returns a device. `device.info` names it. |
| `Texture` | `MTLTexture` (shared storage) | Always CPU-addressable: Apple GPUs and the CPU share memory. `device.new_texture` allocates; `gfx.wrap` describes the program's own memory (a mapped framebuffer, a window surface) without copying it. |
| `CommandBuffer` | `MTLCommandBuffer` + encoder | Reusable. Recording never allocates on the CPU device, and on a GPU only scratch memory; a full buffer (64 commands, 4096 for a GPU) is submitted and recording carries on. |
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
| `image(src, from, dst, x, y)` | Pixels of 0xAARRGGBB mixed in at their own alpha. |

## Backends

- **CPU** (`backend == .cpu`): complete, and the definition of every pixel.
  Loops are written for the C compiler to vectorise; nothing is allocated per
  command.
- **AGX** (`backend == .agx`): Apple's GPUs, through the kernel's Asahi render
  node and nothing else: no Mesa, no EGL, no shader compiler. On the M1's G13 it
  executes on the GPU. On the others (and the fake G17) it names the GPU and
  allocates GPU memory, and the CPU executes over it; `info.gpu_execution` says
  which. It uses the Asahi UAPI that both the native G13 driver and the fake G17
  backend implement (`kernel/drm/ioctl/ioctl.v`).
- **Mesa** (`backend == .mesa`): any GPU Mesa has a driver for, through OpenGL ES
  3.1. It is compiled only with `-d gfx_mesa`, and only such a program links
  libEGL and libGLESv2.

`gfx.open()` takes the Apple GPU where it executes and the CPU otherwise.
`VINIX_GFX=cpu`, `agx` or `mesa` asks for one of them, and `VINIX_GFX=record` for
a device that records and stages as for a GPU and executes on the CPU, which
shows on any machine whether a program waits for the GPU where it must.

### How a GPU executes a batch

The destination is divided into 32x32 tiles, and each tile gets the list of the
commands that touch it, in order (`tiles.v`). Commands a later opaque one hides
in a tile are left out. One compute kernel runs one thread per pixel of every
touched tile: it keeps the pixel in a register, applies the tile's commands to it
one after the other, and stores it once. Blending is therefore ordered without
barriers, and a pixel costs at most one load and one store however many commands
touch it.

- `agx_asm.v` is an assembler for the instructions the kernel needs, and
  `agx_kernel.v` the kernel: a V function that calls it. The machine code is made
  when the device is opened; there is no binary in the source.
- `agx_submit.v` writes the pipeline words and the command stream, submits them
  to a compute queue and waits on a sync object.
- `mesa_d_gfx_mesa.v` is the same kernel as a GLSL compute shader. All its memory
  is one buffer object that stays mapped, so nothing is uploaded or read back.

Recording differs from the CPU in what it does with sources (`gpu.v`). A command
may run after `commit` of many others, so a source in the program's own memory is
copied into scratch memory while it is recorded, only the part that is read; a
texture of the device is read where it is. `scratch` gives a program such memory
to draw into itself. `flush` runs what has been recorded, for a program that is
about to read or write the destination. A batch of fewer than 32768 pixels is
drawn by the CPU, because waking the GPU takes longer than that.

### When a GPU is trusted

Opening a GPU device draws a test picture with every operation and compares it
with the CPU's; a device that gets one pixel wrong, reports an error or does not
answer in two seconds is refused, and `open` goes on to the CPU. A batch that
fails later is drawn by the CPU, which keeps the device: `is_lost` says so.

## Who uses it

The Vinix desktop. Its canvas (`desktop/canvas.v`, `desktop/canvas_gfx.v`)
records rectangles, image patches, glyphs and client window surfaces into one
gfx command buffer, and its framebuffer (`desktop/framebuffer.v`) presents
frames and damage with gfx copies into a texture wrapping `/dev/fb0`, converting
the layout when the display wants red first. With a GPU a frame's scene is
recorded whole and drawn at its end; what the desktop works out pixel by pixel is
collected into small images and recorded too. `desktop/renderer.v` chooses the
device, as Settings' Graphics page asks.

The pixels are the same whichever draws, which the screenshot gallery confirms:
render it twice, the second time with `VINIX_GFX=record`, and compare
(`desktop/tools/screenshot-gallery.sh --compare`).

## Testing and speed

```sh
v -gc none test gfx/
v -gc none -cc clang -cflags '-fsanitize=address,undefined' test gfx/
v -prod -gc none -path '@vlib|@vmodules|.' run gfx/tools/bench.v
v run gfx/tools/agx_vm.v --kernel-dir kernel    # AGX backend, fake G17 in QEMU
v run gfx/tools/mesa_vm.v --kernel-dir kernel   # Mesa backend, llvmpipe in QEMU
v -gc none -o agx_metal_test gfx/agx_metal_test.v   # then run it on an M1 in macOS
```

The tests check each operation against the per-pixel loops the desktop drew
with before, including clipping on every side, overlapping copies in all
directions, every nearest ratio and the bilinear edge pinning.

The Apple GPU kernel is checked three ways. `agx_kernel_test.v` decodes the
instructions the assembler emitted and interprets them, for every pixel of random
batches, against the CPU executor. `agx_metal_test.v` runs the same machine code
on a real M1 under macOS, by replacing the code in a Metal binary archive, and
compares its pictures with the CPU's. `gfx/tools/agx_vm.v` takes a batch through
the kernel's DRM driver, whose fake G17 completes it without executing it. On an
M1 running Vinix, `gfx-gpucheck` and `gfx-gpucheck-mesa` (gfx/tools/gpucheck.v)
compare random pictures and time frames on the GPU with each backend. The Mesa
shader is compared with the CPU in a Vinix guest, on Mesa's software driver.

An M1's GPU takes this long over a 2560x1600 frame (2026-11-30, MacBook Air under
macOS, GPU time alone):

| Frame | ms |
| --- | --- |
| fill | 1.25 |
| blend | 1.32 |
| copy of 1280x800 | 0.41 |
| scale 2x nearest | 1.58 |
| scale bilinear | 1.68 |
| wallpaper and six windows with translucent borders | 1.55 |
| the same with 3000 glyphs | 2.65 |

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
