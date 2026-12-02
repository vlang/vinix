# Native kernel build qualification

The [kernel build recipe](../../tools/development/README.md#rebuild-the-kernel-inside-vinix)
stages immutable source on the controller and builds it as UID/GID 1000
in Vinix. The qualification controller uses a disposable QEMU build guest
and boots each resulting kernel in a fresh guest.

```
v -cc cc run tests/native-guest-tools/development-kernel-main.v \
  /path/to/boot-kernel /path/to/kernel-source-stage /path/to/alpine-devtools \
  /path/to/installed-vlang /path/to/native-busybox /path/to/native-vinix-build \
  /path/to/new-qualification-state
```

To replay a retained x86-64 build ISO, verify the input archive and unpack it
into a fresh private state directory. Place `test.iso`, `init`, `bootstrap` and
`rootfs` directly in that directory.

```
v -cc cc run tests/native-guest-tools/development-kernel-main.v \
  --replay /path/to/kernel-source.json FULL-ISO-SHA256 /path/to/prepared-state
```

The replay checks the ISO and source tree, prepares a fresh evidence disk and
records its QEMU launch in `qemu-replay.json`.

The controller selects the architecture from the source receipt. It requires
QEMU, the matching ISO builder's dependencies, rsync, mke2fs, debugfs and
the matching musl cross-compiler for the V test init. Use
`VINIX_DEBUGFS` if debugfs is outside PATH. The SDK must supply the native
Alpine GCC 14.2, binutils 2.43.1 and make tool layout in the
[test init](kernelguest/core.v), including its shared libraries. The x86-64
SDK also needs the headers, startup objects and libraries for the sampler
generator's userspace link. The V installation, BusyBox and `vinix-build`
are prepared inputs for the selected architecture.

The first guest generates the production kernel plan and executes it twice
in separate private workspaces. It exports the recipe, runner receipts, logs
and ELFs through a disposable ext2 evidence disk. The controller checks the
UID, input and tool hashes, plan hash and each ELF's SHA-256 against its
receipt. The x86-64 receipt also covers the native sampler executable and
its generated C. The x86-64 build guest runs its two private workspaces on two
vCPUs with 12 GiB of RAM. It waits for both builders and copies their evidence
one workspace at a time. Each candidate guest must reach the V test init. A
different kernel SHA-256 leaves the reproducibility gate failing, with both
results retained.

## Observed builds on 1 December 2026

Two UID/GID 1000 builds completed in an 8 GiB ARM64 HVF guest under QEMU
11.1.3 using native Alpine GCC 14.2.0, binutils 2.43.1 and V source revision
`0a4108c8ff538f4a998e9db9b935c1b3e45a6196`. Vinix source revision
`4f1ebb0ac0eb29594258c68b3fcdfd0bebc1bd87` reproduced the same staged
tree pin under umask 022 and 077. The bootstrap was the cross-built
ARM64 kernel from `0ecab55c7a6c96f6f7a46b4a1dd733e76ffcc4f3`.
These builds used temporary assembly and disabled GCC's variable
tracking. An earlier control with piped assembly, variable tracking and
the release bootstrap kernel reached GNU as and reported an allocation
failure.

| Artifact | SHA-256 |
| --- | --- |
| Source tree | `b54fb9472b605b690ab47c74d02a5427c62124fbf031062ebb4ac06a0304abe0` |
| Bootstrap kernel | `43b47680d8525a92a50ace8518c735d89e460b40369902406c779b10f4ea37fb` |
| Native V | `0384b10e440eb54a75e89c2199451608e66d04ffe5fa925b7852e1e951905f89` |
| First native kernel | `3b7144c8224123ae5aeed87771e2f299264d23212690534847eaa15969c8b49d` |
| Second native kernel | `eb5987048dc2200bb8abb752863e309ec58f416513bb944db080985a10eba3cd` |

The first ELF matched its build receipt after extraction and booted to
`KERNEL SELFHOST REBOOT PASS`. A repeat with the maintained controller
reproduced each workspace's hash, verified both original ELFs and observed
the boot marker from both. It recorded `reproducible: false` and returned a
failing reproducibility verdict.

Serial host translations of the same pinned kernel with V `675daad`
produced different C identifiers for an anonymous struct and blank
identifiers under two absolute workspace paths. The packaged native V
compiler derives these names from the source filename. GCC remaps source
paths in DWARF, while generated type and variable identifiers retain the
compiler's path-derived names. The first native ELF contains the blank
identifier `__discard_3286385631751763101_` derived from the full workspace
path to `apple/ans/platform.v`. Diagnostic copies made with
`llvm-objcopy --strip-debug` are byte-identical with SHA-256
`c575c877a3cc3bfdce99fdba7f4152373a3a2866522e16102d09f231454871bf`.
The original V installation failed full ELF qualification.

The source receipt, guest plan, two build receipts and logs, first-ELF
boot transcript, assembler control and generated-C comparison are retained
with checksums under
`/Users/alex/.local/state/vinix/section17-native-kernel-20261201`.
The repeat's completed proof, two original and diagnostic ELFs, and both
reboot transcripts are in its `repeat` directory.

## Reproducible builds with the staged compiler

The [native V stager](../../tools/development/stage-v.v) now adapts the
compiler's anonymous aggregate and discarded binding names. With
`SOURCE_DATE_EPOCH` set, a source inside the project keeps the same generated
name across different absolute workspace paths. The compiler still opens
and tracks the source by its original path.

On 1 December 2026, the patched V `0a4108c8ff538f4a998e9db9b935c1b3e45a6196`
staged as a static ELF on AArch64 and x86-64 with musl GCC 14.2.0. In the
AArch64 HVF guest, the unchanged pinned Vinix source and Alpine SDK from
the earlier control built in two private workspaces as UID/GID 1000. The
controller verified both build receipts and booted both original ELFs.
Their matching SHA-256 was
`2d41b6879abdc317e536f6befdb7680f402825ea0ac3936a5c3bd973f57e7de4`.
The receipt records `reproducible: true`. Both ELFs retain their debug sections.

The two compiler stage manifests and the complete kernel gate are retained
with `SHA256SUMS` under
`/Users/alex/.local/state/vinix/section17-repro.cbpK2j`. The AArch64 compiler
binary pin is `6b244cd591039c4ef6d0592e1a17f539225f0297fede4fdaa436ca6f2c9e24cc`.
The archived `run/initramfs.tar.gz` preserves the expanded build root. The
`run/rootfs-archive.sha256` manifest pins the archive and the original and
restored inventories, which match by bytes, sizes, modes and link targets.

## x86-64 kernel build control

On 1 December 2026 an x86-64 Vinix QEMU TCG guest generated the pinned
plan as UID/GID 1000 using Alpine GCC 14.2.0, binutils 2.43.1 and the same
V source revision as the ARM64 proof. The native sampler built and ran.
Its generated C matched the independent host generation with SHA-256
`faba70e0e6e00738acb95707c61e66c9320db36ba8c3624c63db2686504cf362`.

With controller revision `0a9bcf515`, the first workspace finished the
generated kernel translation unit, lwIP, uACPI and x86 assembly. The
one-hour `vinix-build` deadline expired while GNU make built `cc-runtime.a`,
before the final kernel link. The complete input and result archives,
including the plan, incomplete receipt, native logs, compiler progress
samples and original evidence volume, are retained with `SHA256SUMS` at
`/Users/alex/.local/state/vinix/section17-x86-kernel-20261201`.

## Reproducible x86-64 builds

On 2 December 2026, an offline QEMU 11.1.3 TCG guest with 12 GiB of RAM and
two vCPUs built Vinix revision `4f1ebb0ac0eb29594258c68b3fcdfd0bebc1bd87`
in two private workspaces as UID/GID 1000. The replay used the retained
build ISO from controller revision `ea00b700d402cae5e6f34b9a48469685494a528f`,
the staged V compiler, Alpine GCC 14.2.0 and binutils 2.43.1. The pinned
recipe kept the native kernel's `-O2 -g` profile and allowed two hours per
build step.

The two original x86-64 kernel ELFs were byte-identical and retained their
DWARF sections. Both fresh candidate guests reached
`KERNEL SELFHOST REBOOT PASS`. The controller recorded
`reproducible: true`. Independent readback matched each kernel ELF in the
original evidence disk, its build receipt and its boot ISO. Both native
sampler runs generated the same C as the independent host generation.
The sampler executables differ in the embedded workspace path and GNU
build ID.

| Artifact | SHA-256 |
| --- | --- |
| Source tree | `70bbdc640522ccb51d8e80b4474445fc6c2e6120c39f5440b556e584f77a0a44` |
| Bootstrap kernel | `e74b2e9b8822074e3fe00f4c7b545bbed409d75abc96ffdecd5b27ef7854bdf2` |
| Replayed build ISO | `029a4a779ae62c9403cf64c731bfd423dcc0d59b52bb46295f4723fd891bb1c8` |
| Native V | `5cd454970b077d95d7eca37d03c92e3ae87527b1d0e1041e08fec30a791ce0fb` |
| Both native kernels | `8979916c16d1cf25b2e73dc581c515864a77605a074a970bb0b5c7273c9338a8` |
| Generated sampler C | `faba70e0e6e00738acb95707c61e66c9320db36ba8c3624c63db2686504cf362` |
| Qualification receipt | `412b94a94214681be6c1dfe224e327652b3be3d4c37375a88d9a5035abe75e24` |
| Input checksum manifest | `ed2f633975dbb5002ccc18416ee474f16d154adc4e77936c3b9ed65631bedd38` |
| Result checksum manifest | `d603910660d57e0b616f893bd6b266b85faa873b6bcc985ea2a47e4e3edb6bd3` |
| Replay workspace inventory | `529825641516be1d776ee71c8872e70862147b23f2ada99d470135f8790eb54f` |

The input archive, original evidence volume, plans and receipts, candidate
ISOs, serial logs and readback audit are retained under
`/Users/alex/.local/state/vinix/section17-x86-kernel-20261201`. The
completed replay is in `run11`. Its `RUN.md` records how a later launchd
retry hit the fresh-state guard and replaced the wrapper exit-status file
after the controller wrote the qualification receipt.

Remaining qualification covers a full installed desktop boot, physical
hardware and the combined kernel, desktop, userland and packages rebuild.
