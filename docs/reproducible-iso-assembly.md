# Reproducible ISO assembly

The AMD64 and AArch64 ISO builders honor `SOURCE_DATE_EPOCH` when assembling
an image from the same kernel, uncompressed initramfs, Limine binaries and
host tool versions. Set it to non-negative Unix seconds through the end of
2107 UTC. For a release, use the source commit's timestamp.

```sh
commit=$(git rev-parse HEAD)
export SOURCE_DATE_EPOCH=$(git show -s --format=%ct "$commit")
VINIX_AMD64_KERNEL=/path/to/kernel \
VINIX_AMD64_INITRAMFS=/path/to/unchanged/initramfs.tar \
VINIX_AMD64_ISO=/path/to/vinix-amd64.iso \
    build-support/build-amd64-iso.sh
```

For AArch64, use `build-support/build-aarch64-iso.sh` and the corresponding
`VINIX_AARCH64_*` variables. `VINIX_AARCH64_ISO_EFI` can point to a previously
built, checksum-pinned `BOOTAA64.EFI` with Vinix's Limine compatibility patch.
Otherwise the builder runs the normal Limine source build.

In reproducible mode the builders set the generated initramfs identity entry
to root ownership and the source date. `mtools` uses a UTC clock, a fixed
installer FAT volume serial and an epoch of at least 1980 for FAT dates.
The replaced AArch64 EFI loader receives the fixed clock in a private copy of
the pinned CD boot image. `xorriso` sets the volume and file times and a
deterministic GPT identifier when it writes a GPT. AMD64 keeps the Limine
BIOS installer step. With the variable unset, assembly uses normal host
timestamps. [xorriso reproducibility options](https://scdbackup.sourceforge.net/man_1_xorrisofs.html)

This covers final image assembly with fixed inputs. Record the input SHA-256
digests, source date, tool versions and kernel command line for replay.
Two production kernel ELFs and the compact AArch64 devtools layer have
their own independent rebuild checks. Other initramfs layers and Limine EFI
source builds have separate input and toolchain requirements.
[Kernel reproducibility](reproducible-kernel-builds.md) ·
[AArch64 devtools layer](reproducible-devtools-layer.md)
[Verify an image and its inventory](release-management.md#verify-an-image-and-its-inventory)

## Verification

Run the V fixture with the cached Limine release archive and the patched
AArch64 loader. It verifies the pinned Limine archive through the normal
builder and uses a small synthetic kernel and initramfs.

```sh
v -cc cc run tests/iso-reproducibility/main.v /path/to/new-state \
    build-amd64-iso/limine/limine-binary-12.9.3.tar.gz \
    boot-image/limine-bin/BOOTAA64.EFI
```

The fixture compares the exact ISO bytes over two builds per architecture
with different wall times, time zones, staging paths and source mtimes. It
checks El Torito BIOS and UEFI entries, the volume date, the initramfs
identity marker and its ownership and date, and the AArch64 EFI CD loader.
It also checks refusal of an out-of-range epoch and runs the AMD64 builder
with the variable unset. These checks exercise image assembly with real
bootloaders and synthetic payloads.

On December 1, 2026 the fixture passed on macOS with xorriso 1.5.8.pl02,
mtools 4.0.50 and bsdtar 3.5.3. The workspace preserves the compared ISOs,
the default-clock control, source changes against revision
`1b47dfcb9b46442a89e122129f052e9e157535d6`, input digests and tool versions.

| Architecture | ISO bytes | SHA-256 of each assembly |
| --- | --- | --- |
| AMD64 | 5,163,008 | `8f1ba85936e97d8c8bb6b8897bf2be3f2ace71b18eec14a70514fe7edf660f31` |
| AArch64 | 4,507,648 | `881392275d0612773b47e3b7aa6b05b78b101b3db56a19d25540d861d4da8e3e` |

The evidence is under `~/.local/state/vinix/section18-iso-reproducibility-qualified`.
The verified adjacent `.inventory.json` has SHA-256
`9058e8059cea073c56323bff39d96d913ffb060bf5697eebac2a446b5132ee15`.
