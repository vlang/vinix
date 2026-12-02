# Reproducible native desktop executables

The AMD64 and AArch64 desktop builders take a fixed build timestamp from
`SOURCE_DATE_EPOCH`. The timestamp is Unix seconds from 1970 through 2107.
For a release, use the source revision’s commit time. The AArch64 compositor
cache includes the requested timestamp.

Use `--no-initramfs` to build the static compositor and four desktop services
with an existing Alpine development sysroot. AMD64 uses
`VINIX_AMD64_SYSROOT`, and AArch64 uses `VINIX_AARCH64_SYSROOT`. Put the
architecture’s static musl and GCC runtime, C headers, startup objects and
loader in that sysroot. Set `VINIX_OPTIMIZED_MUSL=0` when supplying a sysroot
whose final musl libraries are already pinned.

## Verify two independent builds

```sh
v -cc cc -path '@vlib|@vmodules|build-support' \
    run tests/native-desktop-reproducibility/main.v \
    /path/to/new-state "$PWD" "$revision" /path/to/ui2 "$ui2_revision" \
    amd64 /path/to/sysroot.tar "$sysroot_sha256" \
    /path/to/v-runtime.tar "$v_runtime_sha256" /path/to/llvm/bin /path/to/lld/bin
```

Use `aarch64` and its sysroot to verify AArch64. The V runtime archive contains
`v`, `v.mod`, `vlib/` and `thirdparty/` at its root. The sysroot and
compiler archives must match their supplied SHA-256 digests. The fixture
extracts the requested Vinix and ui2 commits from Git into fresh trees. Each
build uses its own sysroot, build and cache directories and varies the input
mtimes, time zone and umask. It verifies that an invalid epoch stops each
builder before staging.

The fixture compares the compositor, session manager, time synchronizer,
service runner and diagnostics executable byte for byte. It checks each ELF
architecture, static linkage and installed mode. It installs the services
with the production tool, verifies the diagnostics boot symlink, and compares
USTAR archives of the five executables and the link.

Each build uses a fresh extraction of the verified V compiler and runtime at
the same physical path. This V compiler embeds its executable path and the
time library’s fallback zoneinfo archive path. Replaying a published
executable digest requires the same V installation path. The comparison covers
these native executables and their staged overlay. The full initramfs also
contains base userland and separately staged package and application layers.
[Fixed-input ISO assembly checks](reproducible-iso-assembly.md)

## Bind a qualification to a release image

Build the image manifest tool, then generate a receipt from each architecture's
qualification proof directory.

```sh
vinix_repo="$PWD"
v -cc cc -path "@vlib|@vmodules|$vinix_repo|$vinix_repo/build-support|$vinix_repo/tools/accounts" \
    -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
/tmp/vinix-image-manifest native-receipt x86_64 /path/to/amd64-state/proof > /tmp/native-desktop-amd64.json
/tmp/vinix-image-manifest native-receipt aarch64 /path/to/aarch64-state/proof > /tmp/native-desktop-aarch64.json
```

The tool checks both overlay archives for identical SHA-256 digests and
compares the four input archives to the proof's `inputs/SHA256SUMS`. The
receipt identifies the Vinix and ui2 Git archive commits and records each
archive's `LICENSE` SHA-256. It records the epoch, sysroot, V runtime, native
compiler, linker, strip tool, host C compiler and the qualified overlay by
SHA-256 where applicable. Keep the qualification bundle as the source of the
build logs, license texts and archived inputs.

Set `VINIX_AMD64_NATIVE_DESKTOP_RECEIPT` and
`VINIX_AARCH64_NATIVE_DESKTOP_RECEIPT` to the corresponding absolute receipt
paths for `scripts/deploy-iso.sh` or the desktop builders. Use the same source,
sysroot, compiler installation and `SOURCE_DATE_EPOCH` as the qualification.
The builders install the selected receipt at
`/usr/share/vinix/provenance/native-desktop.json`. The normal image manifest
`record` and `verify` commands check the installed executable types, byte
lengths, modes and SHA-256 digests. They also check the diagnostic boot link's
type and target. When all match, `image.native_desktop` includes the complete
receipt and its SHA-256. Images built without the receipt retain their existing
manifest format.

Generate receipts from trusted qualification evidence. For a published image,
verify the release checksum signature to authenticate the image and manifest,
then verify that the final initramfs matches the embedded receipt. A staged
receipt from an older build fails this check when any covered file changes.
Source license hashes describe the Vinix and ui2 source archives. The
qualification procedure controls build inputs for the five native executables.
[Verify a signed release](release-management.md#verify-a-signed-release)

To exercise manifest recording and verification without building a release,
run the fixture with the tool and the two existing proof directories on the
same filesystem as the new state path. It packages the qualified executables
in small ISO fixtures and retains the receipts and verification logs.

```sh
v -cc cc -path '@vlib|@vmodules|.|build-support|tools/accounts' \
    run tests/native-desktop-release/main.v /path/to/new-state /tmp/vinix-image-manifest \
    "$PWD" /path/to/ui2 "$(command -v v)" /path/to/amd64-state/proof /path/to/aarch64-state/proof
```

## Qualification result

On December 2, 2026, both cold builds per architecture passed on Apple Silicon
macOS. The fixture used Vinix revision
`12ab305e9bf4b2fcf41bf52522f03ff021471802`, epoch `1796198610`, ui2 revision
`ce3579e70bd97d1b05e8df3231d7a88a98a22364`, V 0.5.2 `edda834`, and Homebrew
Clang and LLD 23.1.5.

| Architecture | Compositor SHA-256 | Overlay bytes | Overlay SHA-256 |
| --- | --- | ---: | --- |
| AMD64 | `3e97e6e3162689107f7f3d09e90a74a8428655080ab39a5af0c811354fb1ca9a` | 22,466,560 | `a141f0cdf4f2067a5aaea3d44a461509a13262137966d6c97d9dd24a4c3b204c` |
| AArch64 | `af259674755389baa4728dddd8105c33fb7b349f7e52c379c53ff27acfb96573` | 20,848,640 | `21afb77e287a1efbf04de4271b21dba3e892e31e80929c0c7fc7b93da8bd7631` |

The AMD64 link inputs came from the retained desktop release staging tree.
The AArch64 link inputs came from the prepared production Alpine development
sysroot. The fixture pinned the exact archives and checked them before
extraction. Both builders rejected a negative epoch before staging. The
fixture refused a mismatched input digest before creating a workspace, and
the archive unit tests passed.

Both copies of every executable and overlay archive, build logs, and pinned
source and toolchain inputs are retained at
`~/.local/state/vinix/section18-native-overlay.gLf50v/native-desktop-reproducibility.tar.zst`
with SHA-256
`b4ad363030d487bbdb9bd51b3bfbc3be08bf252f73c610b59e9e8ee6d8d69795`.
The read-back check verified the complete archive root’s bytes, paths,
file types, modes and link targets. Use `zstd --long=27` to decode the bundle.

The release receipt fixture reused those qualified executables for both
architectures. It recorded and verified each fixture ISO and refused the
changed diagnostics link and wrong-architecture proof. The image manifest
tests also covered changed executable bytes and modes, missing and hardlinked
members, duplicate and malformed receipts, and images without native desktop
receipts. The AArch64 content key changed when the receipt was added or replaced.

The fixture manifests used release metadata from checkout
`efeebdae635b6f80b95dabfc674fd20d365ae690`. The native source revisions are
the fixed inputs listed above. Read-back verified the receipts, fixture image
manifests and logs retained at
`~/.local/state/vinix/section18-native-receipt/native-desktop-release-receipts.tar.gz`
with SHA-256
`4a0a39816166e9cd24f3d0a2fc95ef8836979f26d7f51952809ce0ba3800682e`.
