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
new Mac have no keyboard to type at. It warns when the kernel binary is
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
is named ([SSD](../docs/apple-ans.md)).

There is no keyboard or trackpad driver for the M5's MTP yet, and the GPU and
display coprocessor are left alone (`vinix.apple_gpu` and `vinix.apple_dcp`
stay off). `vinix.apple_wifi=1` starts the Wi-Fi, Apple's N1, from a firmware
file that `--n1-firmware` puts into the image ([Wi-Fi](../docs/apple-n1.md)).

An M4 or M5 does not say where an SError came from: the registers that hold it
are locked there, and the kernel does not touch them. With
`vinix.serror=report`, which `build-image` puts on the command line, it reports
the first SErrors and refused register reads and carries on.
