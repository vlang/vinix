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
