# Installed development qualification

Run the qualification from the Vinix checkout. Supply a partition installer
ISO and the matching root archive from the
[native kernel qualification](native-kernel.md), each with its full SHA-256.
The source revision is the full Vinix commit ID from which to build
`util-vinix/lscpu`. For x86-64, add `--arch amd64` before the ISO path.
The default is `arm64`.

```sh
build-support/source-tools/run install-qmp /path/to/vinix-qmp
v -cc cc -path '@vlib|@vmodules|.|tools' run \
  tests/native-guest-tools/development-installed-main.v \
  /path/to/base.iso BASE_ISO_SHA256 /path/to/initramfs.tar.gz SDK_SHA256 \
  VINIX_SOURCE_REVISION /path/to/vinix-qmp /path/to/new-state-dir
```

For the retained x86-64 SDK, verify the checksum of `run9-inputs.tar.zst`
against its manifest and extract `run9/initramfs.tar` into private scratch
storage.

```sh
zstd --long=29 -dc /path/to/run9-inputs.tar.zst | \
  bsdtar -xOf - run9/initramfs.tar > /path/to/x86-sdk-root.tar
```

The controller needs QEMU, `sgdisk`, `bsdtar`, `xorriso`, `dd`,
`debugfs` and a musl cross compiler for the target. Use `VINIX_DEBUGFS`,
`CC_AARCH64` or `CC_AMD64` for tools in nonstandard locations. The state
directory must be new, and its filesystem must support sparse files. The
virtual target disk is 6 GiB. AArch64 macOS uses HVF.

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
and runs the pinned `vinix-build` plan under that account. The plan
executes the four portable tests of the ARM64 `lscpu` parser, builds
`lscpu`, and runs it to check the guest architecture and two online CPUs.
The AArch64 utility reads Vinix `/proc/cpuinfo`. On x86-64, it reads CPUID
data and the online CPU count exposed through the V runtime. V's
`no_backtrace` define supplies compatibility with the musl SDK.

The second boot starts another QEMU process with the same disk and verifies
the persisted receipt, executable and logs against the checksums from the
build boot. It runs the same executable as UID/GID 1000 and compares its
output with the saved output. The controller extracts the evidence directly
from a scratch copy of the VJFS partition. It presents the copied primary
superblock with the ext2 signature and uses read-only `debugfs` to validate
the build plan, receipt, output hashes and target ELF header. The state
directory holds the input manifest, QEMU arguments, serial transcripts and
extracted artifacts.

## AArch64 run on 2 December 2026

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
in their source qualification directories. The portable mount check also
passed on AArch64 with the same built ELF. Its receipt and logs are in
`arm-portable-regression.tar.gz` with SHA-256
`aaa02d0a17607f9026a5fcadbf3bfd008dcd6cb2f7376b32d3fe096743e2a0da`.

## x86-64 run on 2 December 2026

The x86-64 fixture uses QEMU 11.1.3 with TCG. It uses the same `lscpu`
source revision and the Alpine GCC 14.2.0 SDK and native V from the
retained x86-64 kernel build archive. The guest reports its checked
`/proc/mounts` record on COM1 during both disk-only boots. An initial
control completed the build and cold verification and showed that the
kernel's installed-root message was absent from this serial stream.
The controller with the portable mount check passed the complete replay.
Both boots reported UID/GID 1000, x86-64 and two CPUs. All four parser
cases passed, and the host verified the build receipt and x86-64 ELF.

| Artifact | SHA-256 |
| --- | --- |
| Base partition installer ISO | `45e172e160c1f77c2b4a36f33f795fb8c7e6a5d63e6472667ef4a3af8169cc12` |
| Retained kernel inputs | `8730e841f679c20d1f69f2d1fbd53df169274ff8055ae3444f7adc6a0a7d2f47` |
| SDK archive extracted from kernel inputs | `53ef186ec1318e6ce1ce196b124569d1cbbd45b3e7c6b8dfa53403ca8de05563` |
| Native V | `5cd454970b077d95d7eca37d03c92e3ae87527b1d0e1041e08fec30a791ce0fb` |
| Built `lscpu` | `e01e0d1ed96fef28affd8e4689da8f05b2fe1c99c71dc3808ea6e82ada7eb4c1` |
| Result archive | `e8dc39af7035782ac63060fa4a840c0c781964a921aa1b4d952a977162b50cf6` |
| Compressed installed disk | `32bc92540e2977b7d0ddb65c59d09208c73efaa487be8989600492434ce1a71d` |
| Original 6 GiB disk | `1a260eaf40661c961f3806c56a3c29ba9defd06addfbc4291f1373b20e93246c` |

The serial transcripts, extracted build data and 64.7 MiB compressed
disk are retained together with `SHA256SUMS` under
`/Users/alex/.local/state/vinix/section17-installed-development-x86-20261202`.

This qualification covers the installed development fixture and one shipped
userland utility. The installed desktop login and the combined kernel,
desktop, userland and package rebuild remain separate qualification work.
