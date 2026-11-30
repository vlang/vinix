# Base M1 (t8103 / G13G) AGX bring-up contract

This pins the one boot handoff the native AGX driver supports on a base M1, so
that a failed bring-up is a driver bug rather than an unpinned input. Everything
below is what `kernel/gpu/agx/driver/driver.v` actually reads; it is not
a wish list.

Scope is base M1 only. `hw.get_config()` recognises exactly two chip IDs,
`0x8103` and `0x6050`, and only `0x8103` has a complete firmware path.

## The supported handoff

| Input | Requirement |
| --- | --- |
| Bootloader | m1n1 in its Linux/FDT hand-off mode. Vinix consumes a flattened device tree, not the Apple DeviceTree. |
| GPU node `compatible` | `apple,agx-g13g` (preferred) or the older `apple,agx-t8103`. |
| Firmware ABI | 12.3.0 or 13.5.0, published as `apple,firmware-abi` or `apple,firmware-compat`. |
| Firmware image | The image matching the declared ABI. Vinix checks the tuple, not the image. InitData, work commands, microsequences and queue objects select their layouts from this ABI. |

`gpu,t8103` selects the native Apple DeviceTree path instead. That path is not
supported yet, but the gap is now a short named list rather than an open
question. See [native Apple DeviceTree](#native-apple-devicetree) below.
`validate_g13_firmware_compat()` also refuses it, because an ADT carries no ABI
tuple: whoever finishes the native path has to supply one, and the firmware
check is not optional just because a later gate happens to also stop the boot.

## Device-tree properties the driver consumes

### GPU node — addresses

* `reg` with `reg-names` `asc` and `sgx`, or an unnamed `reg` whose first range
  is the ASC and whose second is the SGX aperture. The ASC window must cover
  `0x48` bytes (`ASC_CTL` at `0x44`) and the SGX window `0xD04014` bytes
  (`GPU_ID_CLUSTERCFG` at `0xD04010`).
* `mboxes`, phandle index 0, resolving to a node whose first `reg` range is the
  ASC mailbox.
* `memory-region` / `memory-region-names` naming three reserved regions:
  * `ttbs` — at least 1 KiB (64 UAT contexts × 16 bytes).
  * `handoff` — at least `sizeof(mmu.UatHandoff)`.
  * `pagetables` — at least one 16 KiB UAT page.
* `power-domains`, a list of zero-cell PMGR domain phandles. The driver walks
  the hierarchy up to eight levels deep and enables each domain through
  `aarch64.pmgr` before it reads the GPU identity registers.

### GPU node — performance data

* `operating-points-v2`, phandle to a table with at least two enabled children.
* `apple,min-sram-microvolt` — the SRAM floor, at least 1000 µV.
* `apple,power-sample-period` — nonzero, in milliseconds.
* `apple,perf-base-pstate` — optional, defaults to 1.
* `apple,firmware-version` — optional, up to four cells.

Each enabled OPP child must carry `opp-hz` (64-bit), `opp-microvolt` (one cell
per cluster, so one cell on t8103) and `opp-microwatt`. A child with
`status = "disabled"` is skipped.

**The first entry is the off state.** m1n1 emits `opp00` enabled with
`opp-hz = 0` and `opp-microwatt = 0`, because `calc_power_t8103()` computes zero
power for state 0. It is loaded and published to firmware as a zero-frequency,
zero-power state rather than filtered out: `perf_state_base`, `num_pstates` and
`max_pstate` are all indices into this table, so dropping the entry would
renumber every state above it. `hw.apply_opp_table()` accepts an off state only
at index 0 and only with zero power, and holds every active state to strict
validation — increasing frequency, at least 1000 µW, one voltage per cluster.
`tests/agx-t8103-opp/run.sh` pins this against the stock seven-entry table.

### GPU node — power controller

`load_t8103_power_controller_config()` requires all of:

`apple,core-leak-coef`, `apple,sram-leak-coef` (one cell per cluster),
`apple,avg-power-filter-tc-ms`, `apple,avg-power-ki-only`, `apple,avg-power-kp`,
`apple,avg-power-min-duty-cycle`, `apple,avg-power-target-filter-tc`,
`apple,fast-die0-integral-gain`, `apple,fast-die0-proportional-gain`,
`apple,perf-filter-drop-threshold`, `apple,perf-filter-time-constant`,
`apple,perf-filter-time-constant2`, `apple,perf-integral-gain2`,
`apple,perf-integral-min-clamp`, `apple,perf-proportional-gain2`,
`apple,perf-tgt-utilization`, `apple,ppm-filter-time-constant-ms`,
`apple,ppm-ki`, `apple,ppm-kp`, `apple,pwr-min-duty-cycle`.

`apple,power-zones` is optional but must be a multiple of three cells when
present. The remaining `apple,*` gains, delays and thresholds fall back to the
defaults in `load_t8103_power_controller_config()`.

Every coefficient is carried through as a raw IEEE-754 word and is rejected if
it is not finite. The kernel never executes a floating-point instruction to
build InitData.

## Native Apple DeviceTree

`tools/agx-re/recover_t8103_adt` reads a base-M1 Apple DeviceTree and Apple's
own `AGXG13G` and reports what the native path is actually short of. Both are
staged under `/System/Volumes/Preboot/*/restore-staged` on **any** Apple Silicon
Mac — a macOS install keeps one kernel collection and one DeviceTree per
supported board for restore — so none of this needs an M1 to reproduce:

```sh
make -C tools/agx-re recover-t8103-adt
```

Apple publishes the GPU control loop as little-endian `gpu-*` DeviceTree
scalars. m1n1 republishes the identical set as big-endian `apple,*` FDT cells,
and the names differ by that prefix and nothing else. So
`load_t8103_power_controller_config()` reads either spelling through one
implementation, and **22 of the 26 inputs it requires are already in a native
tree**, including the whole PID/filter coefficient set and the power zone.

Four are not there, at any spelling:

| Missing input | Where Apple gets it |
| --- | --- |
| per-state power | Nowhere. `perf-states` is `{frequency_hz, voltage_mV}` pairs with no power column, and `AGXFirmware::setupConfig` reads a *published* maximum — `gpu-device-max-power`, else `gpu-max-power` — with no computed fallback behind it. Neither name is in a base-M1 tree, staged **or live**. G13 firmware refuses a zero `max_power_mw`, so this one blocks the performance table. |
| minimum SRAM voltage | An m1n1 invention. It clamps the ADT core voltages to a floor Apple's boot data never states. |
| core and SRAM leakage coefficients | Fused, not published. `AGXAcceleratorG13G_B0::calculateGPULeakage` reads one 64-bit word from the fuse aperture, shifts it, masks it, adds one and scales it by a driver-held `f32`. HwDataA wants the two resulting coefficients at `0x3cf4` and `0x3d14`. |

### Confirmed against a live M1

A staged DeviceTree is only a template: its `perf-states` is zero-filled and
`perf-state-count` is 0, because iBoot writes the fused table in at boot. So the
above was re-run against a real MacBookAir10,1 (j313ap, t8103) on macOS 26.3.1:

```sh
# on the M1
ioreg -rw0 -p IODeviceTree -n sgx -d1 -a > sgx.plist
# here
./recover_t8103_adt --live-sgx sgx.plist
```

A live tree has 68 sgx properties against the template's 53, and it supplies
**values, not new inputs** — the same four are still missing. In particular
neither `gpu-max-power` nor `gpu-device-max-power` appears on real hardware, so
the missing per-state power is not an artefact of reading a template.

The fused table it does supply, seven states with the off state first and one
voltage column, `gpu-perf-base-pstate` 1:

| state | MHz | mV |
| ---: | ---: | ---: |
| 0 | 0 (off) | 400 |
| 1 | 396 | 618 |
| 2 | 528 | 650 |
| 3 | 720 | 687 |
| 4 | 924 | 778 |
| 5 | 1128 | 868 |
| 6 | 1278 | 928 |

`tests/agx-t8103-opp/` uses this ladder. Its power column still cannot come from
hardware, and is m1n1-shaped.

The same machine also confirms the static configuration in `hw/t8103.v` and the
runtime identity path. Its `AGXAccelerator` publishes `gpu_gen` 13, `gpu_var`
`G`, `num_cores` 8, `num_frags` 8, `num_gps` 4, `num_mgpus` 1 — matching
`t8103_config()` field for field — with `gpu-core-count` 7 and
`core_mask_list` `[0xfe]`. That is the fused-off seven-core Air the identity
decoder exists to handle, so `apply_g13_identity()` should see
`total_active_cores` 7 against a `core_masks[0]` of `0xfe` there.

### What the M1 Air actually boots

The native path above is not the one this machine takes, which a boot with
`vinix.apple_gpu=1` settled. The M1 Air starts through its existing m1n1/U-Boot
chain and Limine is handed **m1n1's FDT**, so `find_gpu_node()` matches
`apple,agx-g13g` and the m1n1 branch runs. Observed:

```
kmain_thread: init GPU driver...
agx: Probing Apple GPU
agx: loaded 7 t8103 operating points (1 off, 396..1278 MHz, 19488 mW max)
agx: loaded t8103 power controller (1 zone, 8 ms period)
agx: detected chip 0x8103, up to 8 cores
agx: t8103 apple,firmware-compat 13.5.0
agx: only the G13 12.3.0 firmware ABI is being implemented
kmain_thread: GPU driver done
```

Everything before the last two lines is bring-up working on hardware:

* **The operating-point table loads, off state and all.** Seven states with one
  off over 396..1278 MHz is the fused ladder above, arriving through m1n1's
  OPP-v2 translation. Before the off-state fix this table was rejected outright.
* **The power controller loads** — one zone, 8 ms sample period — so m1n1
  supplies all four inputs the native Apple DeviceTree lacks. The 19488 mW
  maximum is `opp-microwatt`, which m1n1 computes itself. **The native-ADT gap
  is not on this machine's critical path**; it matters for booting an M1 without
  m1n1, not for the bring-up in progress.
* **All thirteen G13 ABI self-checks pass.** They print only on failure, and the
  fragment command layout that failed the previous boot was the last one wrong.

### Firmware ABI evidence and current implementation

The boot log above records an earlier implementation that refused 13.5. The
current driver accepts both 12.3 and 13.5 and constructs versioned InitData,
HwData, work commands, queue objects and microsequences. The enum spelling
`v13_5_partial` is retained in code; it no longer means that probe rejects this
ABI. `tests/agx-g13-abi` and `tests/agx-g13-layouts` check the two layouts on
the host. Successful firmware execution still needs the acceptance sequence
below.

Note the spelling. An M1 Air carries `apple,firmware-compat` and no
`apple,firmware-abi` at all, so the fallback name is the one that turns up on
hardware.

The tuple is not m1n1 guessing. That machine's Asahi install pinned its firmware
bundle at install time, and it records which:

```
$ cat "/Volumes/EFI - FEDOR/asahi/SystemVersion.plist"
        ProductVersion          13.5
        ProductBuildVersion     22G74
```

The installed m1n1 firmware bundle and the currently running macOS driver are
separate inputs. macOS 26.3.1 on this Air does not make its m1n1 firmware bundle
speak the macOS 26 ABI. Preserve that distinction when recovering layouts.

### Live M1 failure protocol recovery (2026-10-18)

Connected to the MacBookAir10,1 through the host named in `deploy-to-m1.sh` and
read its SGX/accelerator properties and active Preboot kernel cache. The
`/System/Library/KernelCollections/BootKernelExtensions.kc` file on this machine
is an x86 image; the running ARM collection is selected by `boot/active` under
Preboot and lives at `System/Library/Caches/com.apple.kernelcaches/kernelcache`.

The extracted `AGXG13G` has UUID `AE55928C-9E24-3571-B472-8ECEEB2E5EA1` and
SHA-256 `7a7044d6ce4c9599683b94453e2ea5af0d85a64cce9eebb53e724d3eaca36428`.
`tools/agx-re/check_g13_failure.v` pins these observations to its instructions:

* `AGXFirmware::drainFirmwareEventRing` checks both read and write indices
  against capacity with unsigned comparisons before testing for an empty ring
  or fetching entries. Equal out-of-range pointers are still invalid.
* Event tag 8 has a separate channel-error dispatch; it is not an unknown event
  that the host can just ignore.
* `AGXArmFirmware::isFirmwareStoppedForHostRecovery` tests a shared halt word.
  Its current native runtime offset is `0x4a20`. This is **not** a 13.5 wire
  offset: m1n1's version-independent `InitData_FWStatus` places `halt_count`,
  `halted` and `resume` at `0x10`, `0x20` and `0x30`. The reference-contract
  checker validates this older layout separately.

Vinix now rejects corrupt TX/RX indices before accessing ring memory, retains
a sticky channel error, handles tag 8 as fatal, and polls the G13 halt word even
without an event. Fatal events stop the drain immediately. The worker stops
firmware CPUs before failure callbacks release job resources; it does not
resume queues that have not been repaired. Firmware-control waits also stop
when the worker reports a failure.

Compute batches and paired render submissions write their rings directly,
bypassing `TxChannel.enqueue`. Those paths now check outer channel indices and
inner workqueue write/done indices before publishing anything. They also issue
the full-system publication barrier before advancing each inner and outer
write pointer. Without these barriers firmware could observe a new pointer
before the commands it names were visible. The reference-contract checker
checks the ordering in both publishers as well as the ordinary TX helper.

```sh
v run tests/agx-g13-failure/run.v --sanitize
v run tools/agx-re/check_g13_failure.v path/to/AGXG13G.macho
```

The host fixture executes the production publishers, channel, event,
health-check, worker and shutdown functions with hardware services replaced.
It covers both G13 ABIs, ring wrap/full/empty, malformed indices including equal invalid indices,
all six log subchannels, fatal-event ordering, and shutdown before failure
callbacks. The native fixture also passes on the M1 Air over SSH. These are
protocol checks, not a Vinix boot or a GPU-rendering result. Apple binaries and
live captures remain untracked under `tools/agx-re/build`.

### Verified GPU test deployment (2026-10-18)

Built an isolated snapshot of `f53bb378d`, including the G13 publication and
failure-handling fixes in `a5b3be959`. The AArch64 kernel uses `LIMINE_MP=1`;
the compact desktop image includes the static and GPU desktops, Mesa 25.0.5
Asahi, Firefox, and `run-m1-agx-smoke`. The complete desktop image preflight
passes, including comparison of the archived triangle C source against the
snapshot's V source. The compressed image is 280935554 bytes.

The installed boot profile selects `vinix.apple_gpu=1 vinix.apple_dcp=0
vinix.apple_speakers=0` so this kernel skips speaker initialization entirely.
It retains the Air's existing persistent-partition configuration and inherited
framebuffer.

| Input | SHA-256 |
| --- | --- |
| Kernel | `e983bd8a4f179fbb307edb3df4e5ceeb6dde1bdc6299bdbbe63d4626974073dc` |
| Compressed desktop image | `7c0b8f2b4fb7346e47289b8f806dc83675d1c1f1f057427809a6b5ba247201ae` |
| Limine 12.9.3 EFI loader | `3a23c79b75dd78fbacb6430472ce4aa5e90ef89089a4970459a0282cf44ccb4f` |

Deployed over SSH to the MacBookAir10,1 host named in `deploy-to-m1.sh`.
The exact transferred image passed the desktop GPU preflight on the Air, and
`e2fsck -p` reported its configured Vinix data filesystem clean. The installed
kernel, image, and loader on `disk0s4` match the SHA-256 values above; all four
Limine configuration copies match and include the GPU-on and speakers-off
flags. The existing `m1n1/boot.bin` and `vendorfw/u-boot` boot chain was retained.
The installer synced and unmounted the EFI partition, then reported
`VINIX M1 GPU DEPLOY: VERIFIED (GPU enabled, speakers disabled)`.

The successful installation log is `logs/m1-deploy-install-verified-20261018.log`.
The isolated build and native V deployment helpers remain under
`logs/m1-gpu-deploy-20261018` and `logs/m1-{push,install}-20261018.v`.
The Air was left running macOS for the user to reboot into Vinix. Hardware
boot, compute, and render acceptance remain untested; after boot, run
`run-m1-agx-smoke --rebuild` to exercise the installed native GPU test.

Booted on 2026-11-30 with the GPU off, that kernel panicked in the SSD driver,
which lacks `09edc5419` there. It is not a working baseline.

### Render on the M1 (2026-11-30)

`55b9abb08` was booted on the MacBookAir10,1 with
`vinix.apple_gpu=1 vinix.hang_dump=1 vinix.apple_speakers=0`: the GPU on, and
the SSD, speaker, DCP and Wi-Fi drivers off, so `/root` was in RAM. The kernel
was built with `LIMINE_MP=1` by V `c23cc1e`; Mesa is 25.0.5 Asahi.

| Input | SHA-256 |
| --- | --- |
| Kernel | `02eca11c545160fab3758f05715afb7df115a8d6f17755d580ee72d91874d8f0` |
| Compressed desktop image | `764c9ba95a67f75af7a9b6520ca02d01747e150749a32594083bdcd1777cd7c0` |
| Limine 12.9.3 EFI loader | `3a23c79b75dd78fbacb6430472ce4aa5e90ef89089a4970459a0282cf44ccb4f` |

It reached the desktop, and in a Terminal there:

- `/dev/dri/renderD128` was present;
- `gfx-agxcheck` passed: GPU buffer objects, their addresses, and drawing into
  them, which this API still does on the CPU;
- `run-m1-agx-smoke` printed `VINIX M1 AGX RENDER TEST: PASS`, which it does
  only for the `Apple M1` renderer after checking rendered pixels.

The triangle showed for an instant and the machine kept running: that build
copied its one frame to `/dev/fb0` without the compositor, which then painted
over it. Photographed afterwards, the part of it that no window covered was still
there, and the Terminal showed a second pass and `Apple M1 (G13G B1)`. Later
builds show the frame in a window of its own (`gl-triangle/showframe`).

`cb6968408` was booted next with the SSD driver on as well, its ext2 volume mounted
read-write at `/root` (`vinix.apple_ans=1 vinix.persist=`). It reached the desktop,
and the triangle stayed in a window of its own. The account registered there was
on the disk after a restart and could sign in. The report of `gpucheck` was not
saved: run by the registered user, it could not write to `/root`.

The results were read off the screen and reported by the person at the
machine; no boot log, fault line or telemetry was captured. Of the acceptance
sequence below this covers the render node and one triangle. The clear, compute,
lifecycle, telemetry and recovery steps remain untested.

The builds of November 29 and 30 before `f63c5ae0d` had hung before the desktop,
with the GPU on or off: their timer FIQ had a NULL handler. With that commit the
Air also reaches the desktop with the GPU off.

### The gfx kernel on an M1's GPU (2026-11-30)

gfx now executes on the G13 with a compute kernel it assembles itself
(`gfx/agx_kernel.v`). The same machine code was run on the MacBookAir10,1's GPU
under macOS 26.3.1, through a Metal binary archive
(`gfx/agx_metal_test.v`): 120 random pictures, up to 1200x800 and 60 commands
each, came out with every pixel as `gfx/cpu.v` defines it, and deliberately broken
kernels did not. That checks the instructions. The pipeline words and the command
stream gfx writes, and Vinix's compute path under them, have not run on hardware:
they have been through the kernel's DRM driver with the fake G17 in QEMU
(`gfx/tools/agx_vm.v`). `gfx-gpucheck` is the check to run on the M1; it and the
desktop refuse the GPU and draw on the CPU if any of it is wrong.

## Acceptance sequence

A `/dev/dri` node and an "initialized" log line are not evidence that the GPU
executed anything. In order:

1. **Boot evidence.** Record chip identity, the ABI tuple the driver printed,
   the loaded operating points (`agx: loaded 7 t8103 operating points (1 off,
   396..1278 MHz, ... mW max)`) and the fused topology line. Confirm the render
   node appears.
2. **Compute.** Submit one small compute job that writes a known pattern, wait
   on a firmware-backed fence, and read the result back from the CPU.
   `gfx-gpucheck` does this with gfx's own kernel and `gfx-gpucheck-mesa`
   with Mesa's compiler; each ends in `GFX GPU CHECK: PASS` or says what failed.
3. **Render.** Render an offscreen clear and a triangle, then compare pixels.
   Do not make display-controller takeover a prerequisite: `kernel/main_arm64.v`
   has independent GPU and DCP switches, so keep the inherited framebuffer and
   read back offscreen.
4. **Lifecycle.** Repeat across allocate/free, mapping reuse, process exit and
   several contexts. Check for leaked objects, stale mappings and stuck fences.
5. **Telemetry.** Before and after `run-m1-agx-smoke`, read
   `/sys/class/drm/renderD128/device/agx_stats` and `gpu_memory`
   ([G13 statistics](m1-agx-stats.md)). `jobs` should grow by the submissions
   the test made and `busy_ns` should grow; `pstate` and `util1`..`util4` should
   rise while it renders. `readlink /sys/dev/char/226:128/device/subsystem`
   should end in `bus/platform`, and that device's `uevent` should name
   `OF_FULLNAME=/soc/gpu@206400000` ([DRM sysfs](m1-agx-drm-sysfs.md)). As
   root, `/sys/kernel/debug/dri/0/asahi_stats` should show `messages` and the
   per-kind counts growing between two reads, with `captured_ns` near `now_ns`
   ([raw statistics](m1-agx-stats.md#raw-statistics-in-debugfs)). While a
   GL client runs, `grep -H drm- /proc/<pid>/fdinfo/*` should show
   `drm-driver: asahi` and its memory ([fdinfo](m1-agx-fdinfo.md)).
6. **Recovery.** Keep the serial log. These lines are logged and the GPU keeps
   running, as on Asahi: `agx: Fault addr=...`, `agx: fault event without a
   valid G13 fault register`, `agx: GPU firmware did not halt ...; cannot
   recover`, `agx: channel error names pipe ...; nothing to recover`,
   `agx: no workqueue for channel error slot ...`, `agx: RecoverChannel
   doorbell send failed` and `agx: timed out waiting for RecoverChannel; its
   queue stays pinned`. The last means later device-control commands will also
   time out until the firmware catches up ([RecoverChannel](m1-agx-recover-channel.md)).

The GPU driver initialises before the display and framebuffer drivers
(`kernel/main_arm64.v`), so it is `card0` and `renderD128`. Vinix numbers a
render node 128 plus the card number, where Linux numbers render nodes on their
own; `run-m1-agx-smoke` and Vinix's Mesa patch name `renderD128` directly. If a
boot log shows the GPU as a later card, they will not find it.

### One boot, one report

`gpucheck` collects this evidence in one run, so that one boot of the M1
yields all of it. The M1 GPU image ships it; `v run tools/gpucheck/build.v
gpucheck` builds it alone. For Omarchy's Mesa, copy a root staged with
`tests/omarchy-mesa/stage.v` to `/root/omarchy-mesa`. Then, in a Terminal on the
M1:

```sh
gpucheck                  # report here and in ~/gpucheck-<seconds>.md
vinix-auth run gpu-check  # as root: also asahi_stats and Omarchy's Mesa;
                          # report here and in /root/gpucheck-<seconds>.md
```

Nobody logs in as root. `gpu-check` is an authorised action
([accounts](accounts.md)) that runs exactly `gpucheck`, with no arguments, for an
administrator who gives their password. It runs outside the desktop's session, so
there the triangle goes to `/dev/fb0`.

It does the following, and marks each problem it finds:

- **Boot evidence:** lists every `agx:` line from `/proc/bootlog` except the
  firmware log, which it counts.
- **Identity:** checks the asahi render node's `subsystem` link and its
  `uevent` compatibles.
- **Telemetry:** reads `agx_stats`, `gpu_memory` and `asahi_stats`.
- **Vinix's Mesa:** runs `run-m1-agx-smoke`.
- **Omarchy's Mesa:** chroots into its root and runs `vulkaninfo --summary`,
  `eglinfo -B` and `peglgears`. The renderer must be the Apple M1, and
  `peglgears` must hold memory on the asahi device in its fdinfo while it
  runs.
- **After rendering:** reads the telemetry again and requires completed jobs
  to have grown.
- **Recovery:** counts the lines listed in step 6.

With `/root` on the Vinix disk the report survives reboots, in the home too: homes
are kept in `/root/home`. `tests/gpucheck` runs it in QEMU,
where there is no Apple GPU, and checks that it reports each missing piece.
`--no-render` only reads; it runs nothing.

## Known unproven

* Of the sequence above, the render node and one triangle have passed on
  hardware ([Render on the M1](#render-on-the-m1-2026-11-30)); the other steps
  have not been run there.
* The native Apple DeviceTree path is still gated; see above for the four
  inputs it is short of.
* The ABI check validates the device tree's claim, not the firmware image.
* Userspace is a separate acceptance criterion. The submission interface is
  pinned to a particular Mesa-era UAPI (`drm_ioctl.validate_asahi_25_layouts()`),
  and whether userspace selects the native driver and emits commands and shaders
  this kernel accepts is covered only as far as Vinix's Mesa drawing that one
  triangle. Omarchy's prebuilt Mesa 26.3 runs
  on Vinix in QEMU from a staged glibc root, but QEMU has no Apple GPU
  ([running it on Vinix](m1-agx-mesa-interface.md#running-it-on-vinix)).
