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
The production kernel ELFs, native desktop executables and compact AArch64
devtools layer have independent rebuild checks. Other initramfs layers and
Limine EFI source builds have separate input and toolchain requirements.
[Kernel reproducibility](reproducible-kernel-builds.md) ·
[Native desktop reproducibility](reproducible-native-desktop.md) ·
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

### Replay a desktop release on AMD64

The release fixture uses an actual AMD64 desktop ISO. Supply its previously
verified SHA-256, a source revision for the assembler and the repository-pinned
Limine binary archive.

```sh
v -cc cc -path '@vlib|@vmodules|build-support' \
    run tests/iso-reproducibility/release/main.v /path/to/new-state "$PWD" "$revision" \
    /path/to/vinix-amd64.iso "$iso_sha256" \
    build-amd64-iso/limine/limine-binary-12.9.3.tar.gz
```

The fixture checks the input ISO hash, then extracts its kernel and boot
initramfs. It validates the gzip stream and final USTAR marker and recovers
the original standalone archive bytes by matching the release's existing
image identity. It checks that the file set includes init, BusyBox and a native
desktop ELF.

Each run extracts the same Git revision to a fresh source tree and verifies
its own kernel, initramfs and Limine copies. The two builds use different
working directories, input mtimes, time zones and umasks, plus separate V
temporary directories. Both run the production ISO builder with downloads
disabled. The fixture compares the complete assembled images and checks the
rebuilt kernel and standalone initramfs digests, fixed identity metadata, and
BIOS and UEFI boot catalog entries. The qualification covers ISO assembly
from pinned runtime inputs.

On December 2, 2026, two builds at assembler revision
`099653b6a977cce6d889dfaae0ff87e32f20bb9b` and epoch `1796191120` produced
identical 119,322,624-byte images. Both have SHA-256
`f5ce8e5f72c80ec53eb22dfb12b9ba9b9961793fa21979154bc37b60fd1974c2`.
The source was the retained November 28 desktop release, whose original
inventory verified all 3,251 initramfs entries. Separate QEMU BIOS and UEFI
boots of the assembled bytes unpacked those entries and reached desktop
startup. An incorrect source ISO checksum was rejected before staging.

The complete replay evidence is retained at
`~/.local/state/vinix/section18-desktop-release-repro-9b6296ba2/release-replay.tar.zst`
with SHA-256 `e5a98b0c140dbb07dd07da84023829b541eb92d00ffb7ab5faca0e5376acd147`.
The archive contains both assembled ISOs, both boot logs, the original release
inventory, input checksums, and tool and source identities. A read-back check
verified bytes, paths, file types, modes, and link targets for the complete
archive root. The pinned source ISO and Limine archive are retained at the
input paths recorded in the bundle.

### Replay a desktop release on AArch64

Pass the AArch64 desktop ISO and its recorded checksum to the same fixture.
`--aarch64` enables the AArch64 assembler and boots both outputs with the
supplied EDK2 firmware. The fixture uses HVF on Apple Silicon and falls back
to TCG elsewhere. Set `VINIX_HWTEST_TCG=1` to select TCG on Apple Silicon.

```sh
v -cc cc -path '@vlib|@vmodules|build-support' \
    run tests/iso-reproducibility/release/main.v /path/to/new-state "$PWD" "$revision" \
    /path/to/vinix-arm64.iso "$iso_sha256" \
    build-amd64-iso/limine/limine-binary-12.9.3.tar.gz \
    --aarch64 /path/to/edk2-aarch64-code.fd
```

The fixture recovers the standalone boot archive and checks the native kernel
and desktop ELFs. It compares the AArch64 EFI loader in the ISO filesystem with
the one in the El Torito FAT image. Each cold build receives its own verified
copies of the kernel, initramfs, Limine archive and EFI binary. The rebuilt
image's fixed metadata, EFI loader and recovered kernel and initramfs digests
are checked again. QEMU attaches each assembled image as a read-only optical
disc and supplies the firmware framebuffer used by this desktop release.
Each serial log must show all archive entries unpacked, `/sbin/init` starting,
and the kernel loading the native desktop ELF at its recorded entry point.

On December 2, 2026 the fixture assembled two 131,260,416-byte images at
assembler revision `23101fb56087b17a0f2cd8013dab2c82ab308e1d` and epoch
`1796196218`. Both have SHA-256
`56e21a890302e91b667394257253a77bacbf2d5520f0b6c6e6413296effbf358`.
The retained November 28 release ISO matched its recorded SHA-256. The
kernel, recovered standalone archive and patched EFI loader matched separately
retained inputs from that release. An independent inventory of the retained
ISO verified all 3,052 initramfs entries. Both replayed images reached the
native desktop ELF through EDK2 in QEMU 11.1.3 on Apple Silicon.
The AMD64 default invocation reproduced its earlier image digest, and a
wrong AArch64 source checksum was rejected before staging.

The evidence for fixture revision `a5c5560ce` is retained at
`~/.local/state/vinix/section18-arm-desktop-release-repro-23101fb56/arm-release-replay.tar.zst`
with SHA-256 `c43db704eaa302d688d35c71649a46d653524f673ba8b95e27237e98f014dcd1`.
It includes both assembled images and boot logs, the pinned source ISO,
Limine archive and EDK2 firmware, the source file archive, and the verified
inventory. A complete read-back of the archive matched the original proof
workspace's bytes, paths, types, modes and link targets.
