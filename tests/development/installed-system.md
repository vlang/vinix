# Installed AArch64 development qualification

Run the qualification from the Vinix checkout. Supply an AArch64 partition
installer ISO and the root archive from the
[native kernel qualification](native-kernel.md), each with its full SHA-256.
The source revision is the full Vinix commit ID from which to build
`util-vinix/lscpu`.

```sh
build-support/source-tools/run install-qmp /path/to/vinix-qmp
v -cc cc -path '@vlib|@vmodules|.|tools' run \
  tests/native-guest-tools/development-installed-main.v \
  /path/to/base.iso BASE_ISO_SHA256 /path/to/initramfs.tar.gz SDK_SHA256 \
  VINIX_SOURCE_REVISION /path/to/vinix-qmp /path/to/new-state-dir
```

The controller needs QEMU, `sgdisk`, `bsdtar`, `xorriso`, `dd`,
`debugfs` and an AArch64 musl cross compiler for the test init. Use
`VINIX_DEBUGFS` and `CC_AARCH64` if the tools have nonstandard names or
locations. The state directory must be new, and its filesystem must support
sparse files. The virtual target disk is 6 GiB. AArch64 macOS uses HVF.

The controller stages the pinned Alpine GCC SDK, native V and
`vinix-build` in a fixture ISO. It uses the
[partition installer](../iso-partition-install/README.md) to reject an
occupied target, install a VJFS root on the cleared partition, and compare both
GPT copies and the unrelated partition. The installer boot creates the
developer home on the installed disk and shuts down.

The first boot with the ISO detached starts a new QEMU process with only
the installed disk and networking disabled. The guest checks for the VJFS
root, which the mount table reports as `ext2`. It checks the ownership and
device of its installed tools, sets real and effective UID and GID to 1000,
and runs the pinned `vinix-build` plan
under that account. The plan executes the four existing ARM64
`lscpu` parser tests, builds `lscpu`, and runs it against Vinix
`/proc/cpuinfo`. V's `no_backtrace` define supplies compatibility with the
musl SDK's available symbols.

The second boot starts another QEMU process with the same disk and verifies
the persisted receipt, executable and logs against the checksums from the
build boot. It runs the same executable as UID/GID 1000 and compares its
output with the saved output. The controller extracts the evidence directly
from a scratch copy of the VJFS partition. It presents the copied primary
superblock with the ext2 signature and uses read-only `debugfs` to validate
the build plan, receipt, output hashes and AArch64 ELF header. The state
directory holds the input manifest, QEMU arguments, serial transcripts and
extracted artifacts.

## Observed run on 2 December 2026

QEMU 11.1.3 with HVF installed the fixture on a disposable GPT disk and
booted it twice with the ISO detached. The installed V compiler built
Vinix source `8cb435ab34923c3deea6c9a35110f7b9ec63ab0e` with Alpine GCC
14.2.0. All four parser cases passed. Both disk-only boots confirmed
UID/GID 1000 and reported two AArch64 CPUs from the built executable.

| Artifact | SHA-256 |
| --- | --- |
| Base partition installer ISO | `d9c56abd4c0b6a36ba944233223503545378a974cd88bc924275cb245e05964b` |
| SDK archive | `b2e0db0d085aaab07797657f8516e20e9fe22b87e285c75a592fd9111a39b1df` |
| Native V | `6b244cd591039c4ef6d0592e1a17f539225f0297fede4fdaa436ca6f2c9e24cc` |
| Built `lscpu` | `14d26675bbbf1b17510833397aaa006dc6a8755069fea021608c24ba33765a97` |
| Result archive | `543f359eca5f9dcd6680e9f734c99b93814f0ff1e541f415bb466dc827608d26` |
| Compressed installed disk | `e2448e5422f0cfcdd0105fbe2770e174ff9a9ba1658230629e1923fa0ca31a56` |
| Original 6 GiB disk | `fa9898eb642e54695457fb9aac9b04dcc7260936aea0a722c759ebacae352af8` |

The result archive and `target.img.zst` are retained with `SHA256SUMS`
under `/Users/alex/.local/state/vinix/section17-installed-development-20261202`.
Decoding the archive with `zstd --long=28 -dc` reproduced the original
disk checksum. The input manifest names the original ISO and SDK archive
in their source qualification directories.

This qualification covers the installed development fixture and one shipped
userland utility. The installed desktop login and the combined kernel,
desktop, userland and package rebuild remain separate qualification work.
