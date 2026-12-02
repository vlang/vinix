# Booting Vinix straight from iBoot

Apple silicon Macs start a custom kernel ("fuOS") from any macOS install
whose boot policy allows it: iBoot loads a raw file, enters it at EL2 with
the MMU off, and passes its boot arguments, the Apple DeviceTree (ADT) and a
framebuffer. The loader here is that file. It turns iBoot's hand-off into
the Limine hand-off the kernel already expects, so the same kernel binary
boots in QEMU, on the M1 through m1n1 and U-Boot, and here with nothing in
between:

1. parse the boot arguments and validate the ADT;
2. disarm the watchdog iBoot leaves running (`/arm-io/wdt`, as m1n1 does);
3. load the kernel ELF appended to the loader;
4. convert the ADT to an FDT: Apple's names and little-endian values kept,
   `#address-cells`, `#size-cells`, `reg` and `ranges` re-encoded big-endian,
   `phandle` from `AAPL,phandle`, the root marked `vinix,apple-adt`, and
   `/chosen/bootargs` from the image's command line;
5. build the memory map: RAM is iBoot's `[phys_base, phys_base + mem_size)`
   minus the coprocessor firmware it already loaded (every `segment-ranges`),
   with the kernel and its initramfs kept and iBoot's own data reclaimable;
6. build page tables (HHDM at `0xffff000000000000`, the kernel at its link
   address) and answer the kernel's Limine requests;
7. quiet the FIQ sources m1n1 would (timers, PMU, fast IPI) and enter the
   kernel at EL2 the way Limine 12.8 does on a VHE CPU.

The kernel recognises the converted tree (`devicetree.is_apple_adt()`),
resolves addresses as XNU does -- translation stops at the first bus
without `ranges` -- and drives the interrupt controller from the ADT's
`aic,3` node. Which device addresses take posted writes (Device-nGnRE) it
takes from `/defaults`, `pmap-io-ranges`: PCIe memory and, on the M5 though
not on the M1, PCIe configuration space. Everything else is Device-nGnRnE.

## Build

```
make -C kernel CC=clang ARCH=aarch64 LIMINE_MP=1 V=~/code/v/v -j8
apple-boot/build-image              # -> apple-boot/build/vinix-apple.bin
```

`build-image` takes `--kernel`, `--initramfs` (a ustar archive), `--cmdline`
and, for an image without `--initramfs`, `--n1-firmware`. Without `--initramfs` the image carries the native V `reportcore` as
PID 1, which prints what the kernel found and stays up: the first boots on a
new Mac may have no keyboard to type at. It warns when the kernel binary is
older than its sources.

## Test

```
make -C apple-boot test
```

- `tests/check_converter` rebuilds this Mac's ADT from the IORegistry,
  converts it with the loader's V code through the independent V converter,
  reads it back as the kernel
  does, and checks every node's translated `reg` against the windows XNU
  mapped (on an M5 Max: 233 nodes, 0 differences).
- `tests/qemu_iboot` boots the image in QEMU through a stub that hands
  over as iBoot does (EL2 with E2H set, MMU off, boot arguments revision 2,
  a 30-bit framebuffer at the top of RAM) with a tree that has a watchdog
  behind a translating bus, a firmware segment and an AICv3 described with
  this M5 Max's properties. It passes when PID 1 prints its line, the
  watchdog registers were cleared, the segment is untouched and the kernel
  masked every AIC IRQ. Its timer arrives as an FIQ, as on the Macs.
  `--screenshot out.png` saves the screen,
  `--kernel` picks the kernel, `--no-aic` takes QEMU's GIC path instead.
  `--real-adt` hands over this Mac's own tree (about 2,000 nodes, 726 KB on
  an M5 Max). The watchdog and the coprocessors, which QEMU has not, are
  hidden, and the AIC is given the address of the fake one, so the loader and
  the kernel go through the complete tree on the path an M5 takes.

`apple-boot/tests/run-v-core` checks the public structure ABI,
the converter and boot-runtime goldens with address and undefined-behavior
sanitizers. `apple-boot/tests/fixture-parity --state-dir <new-dir>`
builds the frozen pre-port C fixtures from Git and compares every boot golden
and ten converter cases, including binary FDT output. Maintained fixture
bodies are V; generated C is only a build artifact.

The image packer (`apple-boot/pack`), IORegistry exporter
(`apple-boot/tests/ioreg_adt`) and host commands are native V tools. They use
the same compiler selection as `compile-v`; no Python interpreter is needed.
The QEMU runner owns its emulator group and QMP connection through success,
failure and interruption. `--keep` retains work artifacts in an existing or
new directory. See [the tooling qualification](native-tools.md).

## Install on a Mac

This changes the boot policy of one macOS installation. The Mac's main
macOS stays as it is and keeps its Full Security; the startup picker (hold
the power button) chooses between them.

1. **A macOS install to replace.** Add an APFS volume (Disk Utility, or
   `diskutil apfs addVolume <container> APFS Vinix`, the container from
   `diskutil list internal`) and install the same macOS
   version into it (`softwareupdate --fetch-full-installer`, then the
   installer app, choosing that volume). Finish its setup and create an
   administrator: changing its policy asks for that user.
2. **Put the image where recoveryOS can read it**, e.g.
   `/Users/Shared/vinix-apple.bin` on the main macOS.
3. **Boot into One True Recovery**: shut down, hold the power button until
   "Loading startup options", choose Options, then Utilities > Terminal.
4. In that Terminal:

   ```
   diskutil apfs listVolumeGroups      # the Vinix install's volume group UUID
   diskutil apfs unlockVolume "Macintosh HD - Data"   # if FileVault is on
   bputil -nkcas -v <UUID>              # Permissive Security for that install only
   kmutil configure-boot -c "/Volumes/Macintosh HD - Data/Users/Shared/vinix-apple.bin" \
       --raw --entry-point 2048 --lowest-virtual-address 0 -v /Volumes/Vinix
   ```

5. Restart, holding the power button, and pick the Vinix volume.

A new image needs step 4's `kmutil configure-boot` again, from recoveryOS.
To undo it, run `bputil -f -v <UUID>` there, or delete the volume.

## Reading the screen

The loader draws on iBoot's framebuffer before the kernel takes it over. A
square appears along the top edge per stage -- green 0 boot arguments,
blue 1 ADT, yellow 2 watchdog, cyan 3 kernel loaded, magenta 4 FDT,
white 5 memory map, orange 6 page tables, grey 7 entering the kernel -- and
rows of hex values below them:

| label | value |
|-------|-------|
| `B0` | boot-argument revision, CurrentEL in the upper half |
| `D1` | the watchdog base it disarmed (0: none found) |
| `E0` | kernel entry point |
| `A0` | `phys_base` |
| `A1` | `mem_size`; the top byte counts reserved firmware ranges |
| `C0` | Limine requests answered |

A failure is a red band: the last stage, a code, and a value.

| code | meaning | value |
|------|---------|-------|
| `0001` | boot arguments unreadable | their address |
| `0101` | ADT malformed | its address |
| `0301` | no payload after the loader, or it overruns iBoot's data | payload address |
| `0302` | kernel ELF rejected | its size |
| `0401` | FDT conversion overflowed | bytes written |
| `0501`-`0504` | memory map: too many entries, no room for the late window, too many reserved ranges, no window clear of firmware | the address or size |
| `0A01` | out of memory | request size |
| `0B01`, `0B02` | page tables: a block in the way, a misaligned range | the entry or addresses |
| `0C01` | Limine response arena full | request size |
| `E0xx` | exception, vector `xx`; `E1` ESR, `E2` ELR, `E3` FAR in the rows | ESR |

## What runs on the M5

The kernel boots on one CPU (no Limine MP response, so the other cores stay
where iBoot left them), with the AICv3 up and the timer on FIQ, iBoot's
framebuffer as the console, and the initramfs as its root. The SMC is asked
for the battery, the temperatures and the fans
([battery](../docs/m1-battery.md)); `vinix.apple_battery=0` leaves it alone.
`vinix.apple_ans=1` starts the SSD, read-only unless one Linux partition of it
is named ([SSD](../docs/apple-ans.md), and below).

A restart and switching off go through the SMC, after the SSD and the devices
have been stopped and iBoot has been told in the power chip's scratchpad that
the system came to its end. If the SMC does not answer, a restart is done by
the watchdog; a machine that could not be switched off halts and says so, and
the power button does it. The console has a line from `apple-power:` with what
iBoot left there, and one for whatever went wrong.

The built-in keyboard of a MacBook Pro with an M5 Pro or Max, which hangs on a
coprocessor (the MTP), is started at boot and has not been tried on one yet
([keyboard](../docs/apple-mtp-keyboard.md)); `vinix.apple_keyboard=0` leaves it
alone. There is no trackpad driver, and the GPU and display coprocessor are left
alone (`vinix.apple_gpu` and `vinix.apple_dcp` stay off). `vinix.apple_wifi=1`
starts the Wi-Fi, Apple's N1, from a firmware file that `--n1-firmware` puts into
the image ([Wi-Fi](../docs/apple-n1.md)).

### Keeping files on the SSD

Without this everything is in RAM and gone after a restart. Vinix needs a
partition of its own, made from macOS; it never makes, moves or resizes one,
and writes to no other. Have a backup: this changes the partition map of the
disk macOS is on.

`diskutil list internal` shows the APFS container and the partition it is in,
`disk0s2` in what follows. Take what Vinix is to have from its size:

```
sudo diskutil apfs resizeContainer disk0s2 <new size, e.g. 970g>
sudo diskutil addPartition disk0s2 %0FC63DAF-8483-4772-8E79-3D69D8477DE4% %noformat% 0
diskutil list internal              # the new "Linux Filesystem", e.g. disk0s4
diskutil info disk0s4 | grep "Partition UUID"
```

Then either the whole system lives there, or only the files of `/root`.

**The whole system**, which takes a partition of 4 GiB at least and an image
whose initramfs is one that can be installed (`--initramfs` of the desktop;
not the one `build-image` makes itself). A mark at the beginning of the
partition lets the first start format it and put the initramfs there. Check
the name of the partition twice: this erases it.

```
(printf VINIX-SSD-PROVISION-V1; head -c 4074 /dev/zero) | sudo dd of=/dev/rdisk0s4 bs=4096
apple-boot/build-image --initramfs <tar> --cmdline "vinix.apple_speakers=0 \
    vinix.serror=report vinix.disk=apple-ssd vinix.apple_ans=1 \
    vinix.ans_rw=PARTUUID=<the partition UUID>"
```

The mark is gone after that, and every later start runs from the partition.

**Only `/root`**, with the initramfs as the root as before:

1. **Make the filesystem** with e2fsprogs (`brew install e2fsprogs`). Check
   the name of the partition twice: this erases it.

   ```
   sudo $(brew --prefix e2fsprogs)/sbin/mke2fs -t ext2 -b 4096 -I 256 \
       -O filetype,sparse_super,large_file,^has_journal,^resize_inode,^dir_index \
       /dev/disk0s4
   ```

2. **Name it to the kernel**, and install the image again:

   ```
   apple-boot/build-image --cmdline "vinix.apple_speakers=0 vinix.serror=report \
       vinix.apple_ans=1 vinix.persist=PARTUUID=<the partition UUID>"
   ```

It is mounted at `/root`, and the start stops if it cannot be. After the
machine was switched off without Vinix being told, the filesystem has to be
checked before it is mounted again: `sudo $(brew --prefix
e2fsprogs)/sbin/e2fsck -f /dev/disk0s4` from macOS. What it can hold, and what
it cannot, is in [apple-ans-rw-root.md](../docs/apple-ans-rw-root.md).

Start once with `vinix.apple_ans=1` alone before that. It writes nothing to
the SSD and lists what it found, with the UUID of every partition.

None of this has run on an M5. What was run is the whole of it in QEMU with
this Mac's own tree, against the models of the SSD, the SMC, the power chip and
the keyboard that the host tests have: what was written before a restart was
there after it, both ways, and `e2fsck` found nothing to say about the second.

An M4 or M5 does not say where an SError came from: the registers that hold it
are locked there, and the kernel does not touch them. With
`vinix.serror=report`, which `build-image` puts on the command line, it reports
the first SErrors and refused register reads and carries on.

## Google Pixel 6a (Bluejay)

The bring-up image runs Vinix from RAM on one CPU and uses the bootloader's
panel scanout for a software-rendered console. Its default PID 1 checks
`/dev/fb0` and prints `Vinix boot complete.` after the timer wakes it.
Touch input, internal storage, and phone peripherals remain future driver
work. A physical Bluejay boot still needs verification.

Build with V, Clang, LLD, LLVM binutils, and OpenSSL on the host. Run these
commands from the Vinix checkout after fetching the pinned kernel
dependencies with `kernel/get-deps` if needed.

```sh
make -C kernel ARCH=aarch64 ARM64_MARCH=armv8.2-a CC=clang -j8
make -C apple-boot fdt
apple-boot/pixel6a --kernel kernel/bin/vinix --output /tmp/vinix-bluejay-boot.img
```

If LLVM is outside the default Homebrew path, pass `LLVM=/path/to/llvm/bin`
to the loader build and `AR=/path/to/llvm/bin/llvm-ar` to the kernel build.
The packer emits an Android v4 image with an AVB SHA256/RSA2048 hash footer.
It generates a temporary development key by default. Pass `--key` to sign
with an existing RSA-2048 development key. `--initramfs` accepts a compact
Vinix ustar archive, optionally gzip-compressed, with its own `/sbin/init`.
The complete payload has to fit the 64 MiB Bluejay boot partition.
[AOSP boot image header](https://source.android.com/docs/core/architecture/bootloader/boot-image-header),
[GS101 board configuration](https://android.googlesource.com/device/google/gs101/+/8a765c00b608f32f07976a82ead9cc13bf1c8652/BoardConfig-common.mk).

On an already-unlocked Pixel 6a, enter the bootloader with Power and Volume
Down. Confirm that the product is `bluejay`, then boot the image once over
USB. Unlocking a locked phone erases its data. A separate Bluejay project
observed temporary fastboot boot with a development-signed AVB footer on
bootloader `bluejay-16.3-13642543`.
[Google's bootloader unlock documentation](https://source.android.com/docs/core/architecture/bootloader/locking_unlocking),
[PixOS Bluejay hardware results](https://pixos-project.github.io/pixelios-site/devices/google/bluejay/GATE0_RESULTS/).

```sh
fastboot getvar product
fastboot boot /tmp/vinix-bluejay-boot.img
```

The loader consumes the live device tree from the phone's active
`vendor_boot` and overlays. It reuses Vinix's ELF loader and Limine handoff,
and uses the high RAM banks reported by firmware for allocations. Vinix's
existing GICv3, ARM timer, and simple framebuffer drivers handle the
interrupts and CPU rendering. The Bluejay-specific handoff stops the cluster
watchdogs and restores the DECON trigger so the firmware's scanout can pick
up new pixels. The stock-tree fallback uses the 1080×2400 framebuffer at
`0xfac00000` observed on Bluejay.
[Google's Bluejay device tree](https://android.googlesource.com/kernel/devices/google/bluejay/+/refs/heads/android-gs-bluejay-6.1-android16/dts/gs101-bluejay-mp1_0.dts),
[Linux GS101 device tree](https://github.com/torvalds/linux/blob/master/arch/arm64/boot/dts/exynos/google/gs101.dtsi),
[Linux Samsung watchdog driver](https://github.com/torvalds/linux/blob/master/drivers/watchdog/s3c2410_wdt.c),
[postmarketOS DECON trigger](https://gitlab.com/postmarketOS/pmaports/-/blob/v26.06/device/testing/soc-google-gs101/00-enable-fb.sh).

Run the host regression with QEMU, DTC, and OpenSSL. It checks the Android
container and AVB signature, boots its exact ARM64 payload from both EL1 and
EL2 on Cortex-A55, and checks what the software console wrote to RAM.

```sh
apple-boot/tests/qemu_fdt kernel/bin/vinix apple-boot/build /tmp/vinix-bluejay-test
```

The 2026-12-02 host run passed both QEMU entries on `e165664bc` with
the port in this change. The image, serial logs, framebuffer dumps, and
checksums are in
`/Users/alex/.local/state/vinix/bluejay-boot-20261202.tar.gz`.
The archive SHA-256 is
`35e0b6a394cdb1e65ce923f99d26669a18b3d741331b486a6927bf297cf6b0a2`.

### Desktop capture

Build the ARM64 kernel and FDT loader above. With QEMU, DTC, and ImageMagick
on the host, build and boot the compositor as PID 1 in a RAM-only fixture.

```sh
scripts/build-desktop-aarch64.sh --no-initramfs
apple-boot/tests/qemu_mobile kernel/bin/vinix apple-boot/build \
    build/vinix-desktop /tmp/vinix-bluejay-desktop
```

QEMU's `virt` machine runs the Cortex-A55 model used for the Pixel 6a's
efficiency cores. The desktop renders on the CPU and the test reads the guest's
software framebuffer over QMP. It writes `vinix-pixel-6a.png` at the panel's
native 1080 × 2400 pixels alongside the serial log, DTB and QEMU command.
[Google Pixel 6a hardware specifications](https://support.google.com/pixelphone/answer/7158570/pixel-phone-hardware-tech-specs?hl=en-GB).

The 2026-12-02 capture passed with QEMU 11.1.3 on `6f3d52a9e` plus the
portrait layout change and the kernel from the Bluejay boot run above. The
mobile layout, window placement and Start menu paging checks passed. The
taskbar thumbnail assertion also failed on baseline `8fbad9e4e`.

The screenshot, framebuffer, logs, and checksums are archived at
`/Users/alex/.local/state/vinix/bluejay-desktop-20261202.tar.gz`.
The archive SHA-256 is
`ffb54cfcbfd06c0332bb079ecf750034e3b148ff7d4257114b045b5ee33d5788`.
