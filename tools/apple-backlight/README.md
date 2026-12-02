# Apple DCP internal-panel backlight

Vinix has a hardware backlight transport for base M1/t8103 machines. It
boots DCP through RTKit, completes the versioned IOMFB shared-memory handshake,
preserves m1n1's inherited framebuffer and locked display-DART mappings, and
submits brightness-only swaps. Once firmware publishes the internal backlight
service and `Brightness_Scale`, the driver creates `/dev/apple-panel-bl` for the
desktop Display settings page.

The M1 EFI desktop deployment enables the driver for the built-in panel:

```sh
./scripts/deploy-m1-efi.sh --desktop-initramfs --apple-dcp /path/to/mounted/esp
```

The deployment writes `vinix.apple_dcp=1` and keeps the firmware display mode.
If the panel goes blank during boot, select **Vinix without Apple DCP** in
Limine, or redeploy with `--no-apple-dcp`. The default `desktop-gpu` and
`desktop-brightness` profiles start DCP on the firmware's primary output.
Use these profiles when booting on the built-in panel. The `desktop` profile
enables automatic output selection. The `desktop-basic`, `desktop-sound`
and `studio` profiles skip the DCP probe. Shell deployments can request it
with `--apple-dcp`.

To try the built-in panel path for one boot on an existing automatic install,
edit the **Vinix** entry in Limine and remove `vinix.display=auto`. Keep
`vinix.apple_dcp=1` on the command line.

The transport supports t8103 internal panels and the 12.3 and
13.3/13.5-compatible IOMFB layouts advertised by the m1n1 device tree. The
M1 Air can also use the transport for optional native panel modesetting.

## What is implemented

`kernel/gpu/dcp/backlight/core/core.v` is native V with no heap allocation,
MMIO, firmware messaging, or floating point. It provides:

- Asahi's packed calibration-table interpolation for 2–509 nits, further bounded
  by the panel maximum and any lower firmware write limit. For the J313 M1 Air
  panel, Linux-Aurora found that firmware rejects requests above 394 nits.
  This limit leaves inherited brightness and firmware readback intact.
- Little-endian, unaligned-safe updates of **only** `bl_unk`, `bl_value` and
  `bl_power` in the verified 12.3 and 13.3 wire-layout families. Unknown layouts
  and short buffers fail without modifying the buffer. The host tests derive
  the offsets independently from packed reference structures.
- Strict whole-write decimal parsing, bounded inputs and range checking.
- Coalesced requests, at most one active brightness transaction, unique retry
  tokens, rejection of stale/duplicate completions, retained requests after
  failure and suspend, and no change to the inherited brightness on attachment.
- Separate requested and firmware-reported brightness. A successful submission
  never invents an actual measurement. Property 15 is divided by the nonzero
  `Brightness_Scale` supplied by the transport.

`kernel/gpu/dcp/backlight/backlight.v` adapts the core to Vinix's resource
and devtmpfs interfaces. The real t8103 transport registers it only after a
successful firmware handshake. It creates a character device gated to the active
seat, invokes the scheduling hook outside its state lock, supports offset-aware
text reads, and refuses writes while offline. The resource and callback context
have boot lifetime. The driver registers one internal panel at boot.

The core is platform-independent and tested directly with V. State is stored
inline in the resource; there is no opaque C allocation or custom C ABI.

`kernel/gpu/dcp/backlight_transport.v` provides the hardware backend. It
discovers both DCP and PIODMA DARTs from DT relationships. It accepts the DMA
window in a five-argument `iommus` specifier or the older provider property
`apple,dma-range` for a one-argument DCP specifier. It adopts locked m1n1
page tables, installs reserved firmware mappings, services RTKit buffers and
IOMFB callbacks, validates firmware-requested MMIO mappings, and runs a polling
worker so a brightness write does not depend on compositor activity. Any
protocol error poisons the session and takes the character device offline.

IOMFB firmware can acknowledge a command with a zero-length mailbox message.
Vinix validates the acknowledgement against the outstanding command and reads
its reply from that command's shared-memory slot. Commands issued during
callbacks use the next aligned slot in the same transmit buffer.
[m1n1 IOMFB trace decoder](https://github.com/AsahiLinux/m1n1/blob/main/proxyclient/hv/trace_dcp.py#L744-L789)

The transport allows a bounded wait after power-on for the backlight match and
scale callbacks. It also requeues the last user request when firmware requests
brightness restoration (IOMFB D593). Linux-Aurora's J313 cold-power-on workaround
clears scanout before powering the panel off and relies on DRM modesetting to
bring it back. That recovery requires display ownership beyond Vinix's current
inherited-framebuffer path.

## Hardware status and scope

The linked ARM64 kernel builds, and the platform-independent protocol/layout
tests pass. Physical M1 validation is still required for brightness changes,
readback, idle updates, failure handling, and resume. On a successful boot the
kernel prints:

```text
dcp-backlight: /dev/apple-panel-bl online (write limit ... nits, scale ...)
```

If that line is absent, collect the relevant lines from the laptop's Terminal:

```sh
grep -Ei 'apple bring-up|dcp|dart:' /proc/bootlog
```

These messages show whether DT discovery, DART handoff, RTKit boot, or the
IOMFB callback handshake failed. On an RTKit timeout the log names the
missing handshake reply and records the DCP CPU and mailbox status.

On December 2, 2026, an M1 Air running Vinix 0.1.0 reported a 2560×1600
firmware framebuffer. Its boot log showed a DCP RTKit timeout before
protocol negotiation and no `/dev/apple-panel-bl`. The bounded wake
polling and failure diagnostics built for ARM64 from `bc371fd1b` plus
this change. The sanitized RTKit tests covered delayed and silent wake
replies. The live capture, build, and checksums are in
`~/.local/state/vinix/m1-backlight-rtkit.kLjPDO/`. Physical testing of
the diagnostic build is pending.

For a physical check, boot the M1 Air on its internal panel. Read
`/dev/apple-panel-bl`, write two separated levels within its reported range
from a privileged shell, and watch the panel and `actual_nits` settle after
each write. The visible backlight must change. Aurora has seen J313 firmware
accept levels and report readback while its backlight remains at the inherited
level. [Aurora J313 power-on sequence](https://github.com/omacom/linux-aurora/blob/bed544bdf93a496ebf70ba180923bab12b6e01cf/drivers/gpu/drm/apple/dcp.c)

In the desktop, press each of the built-in brightness keys and hold one for
repeat. The requested level should step by five percentage points until it
reaches the slider limit. Check this with Terminal focused as well as on the
empty desktop. Hold Fn for ordinary F1/F2 input. Release alone should leave
brightness unchanged.

There is no PWM/GPIO fallback and no software dimming masquerading as hardware
brightness. External-display handoff explicitly keeps this internal-panel DCP
path disabled.

## Driver contract

After identifying the internal panel, selecting a verified wire layout,
matching the backlight service, and obtaining the panel maximum and
`Brightness_Scale`, the transport calls:

```v
register_panel(layout, maximum, write_limit, scale, initial_raw, initial_known,
    context, notify) ?&Backlight
```

`notify` must queue nonblocking work, including when no other frame is pending.
It is called without the backlight lock. All V adapter methods run in task
context; interrupt handlers must enqueue work instead of taking its task lock.
The worker must avoid losing a notification arriving while a swap is in flight:
after every completion, check/prepare again until there is no pending update.
Do not spin indefinitely on a firmware failure.

For each actual swap, call `prepare_swap` with the real versioned swap structure
at the start of the full RPC input buffer. A zero token means no brightness
update. For a nonzero token, keep that exact token with the RPC completion and
call `complete_swap(token, accepted)` only after validating the endpoint,
context, request identity, response size and firmware status. Never interpret
successful mailbox transmission as firmware acceptance.

A timeout faults/quiesces the transport before reuse of a command channel or
shared buffer. The backlight core's software retry token is not a substitute
for that protocol-level recovery. Keep DMA buffers mapped/alive until the
firmware is stopped or its use of the buffers is definitively finished.

Call `publish_nits` only for decoded property-15 messages from the active
firmware session. Drop callbacks from earlier sessions, including old property
notifications (unlike completions, the property payload has no backlight token).
The firmware reports actual values; they can legitimately lie outside the
writable calibration range and must not be replaced by the requested value.

Call `set_online(false)` before suspend, reset or fault. It rejects new writes,
invalidates actual readback and cancels active software tokens while retaining
the user's desired value. After transport recovery, call `set_online(true)` and
schedule a new swap. Do not reinitialise the V state on resume, which would reset
the monotonically increasing transaction-token namespace. The layout and scale
must remain unchanged for this device lifetime; firmware upgrades require a new
boot/validated attachment rather than silently reusing an old layout.

## Userspace interface

With the driver online, the device ABI is:

```sh
cat /dev/apple-panel-bl
printf '100\n' > /dev/apple-panel-bl  # absolute nits, NOT percent
```

A read has the following shape (illustrative numbers):

```text
requested_nits=100
actual_nits=99
min_nits=2
max_nits=400
pending=0
online=1
```

`requested_nits` is `unknown` until the first user request. `actual_nits` is
`unknown` until a firmware report or a trusted initial report is available.
`pending=0` means the current request has a successful firmware response, not
that an exact luminance has been measured. Actual nits can differ due to
quantisation. A write accepts one complete decimal value with an optional
single trailing newline; it reports that the request was queued. Signs,
whitespace, NUL bytes, multiple values, off commands and values above the
advertised maximum are rejected. Separate writes are separate requests.
Reads snapshot current state per read operation, not per open file descriptor.

## Native M1 Air panel modesetting

Boot with the internal panel selected. Add `vinix.apple_dcp_modeset=1` to the
Limine kernel command line alongside `vinix.apple_dcp=1`. The M1 installer
already preserves the native boot resolution when Apple DCP is enabled. The
native path needs the J313's 2560×1600 boot framebuffer and the matching
display-DART reservation from m1n1.

Read the firmware's timing IDs and their refresh rates in millihertz.

```sh
cat /sys/class/graphics/apple-panel/modes
cat /sys/class/graphics/apple-panel/mode
```

As root, write one listed ID to queue a timing change. Read `mode` again
after it leaves `queued` or `running`. The driver reports `active` only after
firmware confirms the scanout swap. The initial inherited timing is reported
as `unknown`. A `faulted` status means firmware left the timing or scanout
unconfirmed and further mode changes require a reboot.

```sh
printf '%s\n' "$timing_id" > /sys/class/graphics/apple-panel/select_timing
cat /sys/class/graphics/apple-panel/mode
```

The driver sets the timing over IOMFB and scales `/dev/fb0` to the selected
output dimensions as the console and desktop draw into it. The mode list
contains progressive SDR RGB timings the driver can use with that buffer.
Boot without `vinix.apple_dcp_modeset=1` to use the inherited timing and keep
brightness controls. [Aurora timing parser](https://github.com/omacom/linux-aurora/blob/bed544bdf93a496ebf70ba180923bab12b6e01cf/drivers/gpu/drm/apple/parser.c),
[Asahi IOMFB modesetting and swaps](https://github.com/AsahiLinux/linux/blob/asahi/drivers/gpu/drm/apple/iomfb_template.c),
[m1n1 reserved display mappings](https://github.com/AsahiLinux/m1n1/blob/main/src/kboot.c).

Use the external display handoff profile for Studio Display. Base M1 routes
USB-C displays through an external DCP with its own link training.
[External display handoff](../../docs/apple-studio-display.md),
[Asahi display routing](https://asahilinux.org/docs/hw/soc/display-controllers/).

## Run the tests

From the repository root, without kernel dependencies:

```sh
V=/path/to/v sh tools/apple-backlight/test.sh
V=/path/to/v sh desktop/tools/test-settings.sh
v -gc none -path "@vlib|@vmodules|$PWD/kernel" -stats tests/apple-dcp-modeset/codec_test.v
```

`VFLAGS` can choose the compiler, C backend or sanitizers for generated code.
V is required; missing tools are errors rather than skipped validation.
`tools/apple-backlight/core_test.v` is staged beside the real core and run by V.

The tests cover all 508 supported nit values, golden calibration transitions,
all single-byte parser suffixes, packed V reference structs and every short-buffer
length, unchanged non-backlight bytes, atomic initialization, pending requests,
coalescing, failed transactions, stale/duplicate completions, recovery, unknown
readback, capacity bounds and token/generation overflow. They also cover the
separate J313 write limit and firmware-initiated brightness restore. The
desktop tests round-trip commands and snapshots through this actual V core.

Both the Vinix-pinned V 0.4.10 and the V 0.5.2 bootstrap run the core/client
tests. The current ui2 checkout needs the newer compiler for UI/full desktop
builds. A complete native desktop build and linked ARM64 kernel build have
passed. This is not a physical-hardware test.

## Source provenance

Primary sources inspected on 2026-09-06:

- Vinix `kernel/modules/gpu/dcp/iomfb.v`, blob
  `3e1d3f9d264fccd685d099a1a31ddb13a9011147`, and `dcp.v`, blob
  `3dc10b5d1f7beb7c45bef237dede8170bb8f719f` at the original implementation base `cf9d952376ca96af721a182b3604a07742717050`.
- Asahi Linux `drivers/gpu/drm/apple/dcp_backlight.c`, blob
  `9eb0c7d4eb5345178f802e55dc8e8a3dbdbea8cd`: calibration tables/interpolation.
- Asahi Linux `drivers/gpu/drm/apple/iomfb_template.h`, blob
  `8efab49cc53d08964a5da5476fb99c050923aaa2`: packed wire layouts.
- Asahi Linux `drivers/gpu/drm/apple/iomfb_template.c`, blob
  `cf40e273a2f43cd6576857f45e89a9edb4e5c841`: backlight-service matching,
  `bl_unk=1`, `bl_value=dac`, `bl_power=0x40`, property/scale handling.
- Asahi Linux `drivers/gpu/drm/apple/iomfb.h`, blob
  `7903fad4040677d971c1691657e56a3e3e5ee831`: message fields and property 15.
- Asahi Linux `drivers/gpu/drm/apple/iomfb.c`, `iomfb_v12_3.c` and
  `iomfb_v13_3.c`: shared-memory channel layout, nested RPC/callback handling,
  boot sequencing and versioned callback tables.
- Asahi Linux `drivers/iommu/apple-dart.c` and m1n1 `src/dart.c`/`src/kboot.c`:
  t8103 PTE encoding, locked-DART handoff and reserved display mappings.
- Vinix `kernel/modules/dev/pointerdev/pointerdev.v`, blob
  `67c3eab401ff4c071543101e4ff90efd7b847030`: resource method signatures.

Omarchy's pinned Linux-Aurora kernel documents the J313 write limit and D593
restore. [DCP driver](https://github.com/omacom/linux-aurora/blob/bed544bdf93a496ebf70ba180923bab12b6e01cf/drivers/gpu/drm/apple/dcp.c),
[IOMFB handlers](https://github.com/omacom/linux-aurora/blob/bed544bdf93a496ebf70ba180923bab12b6e01cf/drivers/gpu/drm/apple/iomfb_template.c).

Upstream source locations:

```text
https://github.com/vlang/vinix/tree/cf9d952376ca96af721a182b3604a07742717050
https://github.com/AsahiLinux/linux/blob/asahi/drivers/gpu/drm/apple/dcp_backlight.c
https://github.com/AsahiLinux/linux/blob/asahi/drivers/gpu/drm/apple/iomfb_template.h
https://github.com/AsahiLinux/linux/blob/asahi/drivers/gpu/drm/apple/iomfb_template.c
https://github.com/AsahiLinux/linux/blob/asahi/drivers/gpu/drm/apple/iomfb.h
https://github.com/AsahiLinux/linux/blob/asahi/drivers/gpu/drm/apple/iomfb.c
https://github.com/AsahiLinux/linux/blob/asahi/drivers/iommu/apple-dart.c
https://github.com/AsahiLinux/m1n1/blob/main/src/dart.c
https://github.com/AsahiLinux/m1n1/blob/main/src/kboot.c
```

The V core and tests are offered under GPL-2.0-only OR MIT, retaining the
Asahi contributor notice. The V adapter is GPL-2.0-or-later, consistent with
Vinix. The MIT option's text is in `LICENSE.MIT` in this directory.
