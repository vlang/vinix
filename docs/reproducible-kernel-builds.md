# Reproducible production kernel builds

The AMD64 and AArch64 production kernel builders reproduce the complete
unstripped ELF with the same source revision, pinned kernel dependencies,
toolchain and `SOURCE_DATE_EPOCH`. Set the epoch to the source commit's Unix
timestamp. The release build scripts pass this variable to the kernel.

```sh
revision=$(git rev-parse HEAD)
export SOURCE_DATE_EPOCH=$(git show -s --format=%ct "$revision")
scripts/build-amd64.sh --no-userland --no-iso
scripts/build-aarch64.sh --no-userland --no-iso
```

The kernel uses a fixed seed for LLD's function-section shuffle by default
when the epoch is set. The compiler maps paths from the private build
directory to `/usr/src/vinix/kernel` in the ELF. The build also gives V's
generated identifiers for ignored locals stable names. A source-date change
rebuilds affected objects. An unset source date leaves ordinary builds on
their host debug paths and default random link layout. A caller overriding
the LLD seed must use the same positive value in both builds.

## Verify two independent builds

With Clang, LLD, LLVM ar and V on `PATH`, run the fixture from this checkout.
The final argument is an optional local cache of the kernel's dependency Git
repositories and original nanoprintf header. The fixture checks out and
validates the pins from the tested revision via `kernel/get-deps` on each side.

```sh
v -cc cc run tests/kernel-reproducibility/main.v \
    /path/to/new-state "$PWD" "$(git rev-parse HEAD)" "$PWD/kernel"
```

The fixture extracts the tracked kernel build inputs twice and builds both
architectures through the normal kernel-only release scripts. It uses
different absolute source and output paths, time zones, job limits, and
`kernel/main.v` mtimes. Each build starts with empty kernel output and
private V temporary files and cache. The fixture records the exact tracked
input archive, dependency pins, tool versions and binary SHA-256 digests,
and the V library file digests. It checks each executable's architecture
and retained debug information and compares the complete ELF bytes.

The December 1, 2026 replay built revision
`922a33ab3d5fd15ed11841a9f654317b7c1a5d81` using epoch `1796148094`,
V 0.5.2 `675daad`, Homebrew Clang and LLD 23.1.5, and GNU Make 3.81
on Apple Silicon macOS 27.2.

| Architecture | ELF bytes | SHA-256 of each rebuild |
| --- | ---: | --- |
| AMD64 | 32,847,576 | `80fa4468d43e3164828c2b4a7b67ea786a2f66c7e221a1b79d27bde890073863` |
| AArch64 | 37,574,936 | `85b243229aecf645666a8db88b54d234ece7a43b950c1f5cf9f15a16ee931d7a` |

The verified archive is
`/Volumes/V18RebuildProof/section18-kernel-reproducibility-922a33ab3.tar.zst`
with SHA-256
`64d113056ee4773e14d5d9281793597e28f7f03a00d61d74b55617e0f697ca05`.
The RAM volume retains the archive and original proof while host disk space
prevents copying them to persistent state. Decode with `zstd --long=28`.

An incremental control at `38c353a35` confirmed that repeating the same
epoch leaves the object untouched and switching to an unset epoch recompiles
it with its host debug path. GNU Make 3.81 compares mtimes at whole-second
resolution, so an epoch change gives the replacement stamp a fresh second.

The qualification covers production kernel ELFs with the same host
toolchain. Userland and other initramfs layers, Limine EFI source builds,
ISO boot, and full release reproduction require their own qualification.
See [reproducible ISO assembly](reproducible-iso-assembly.md) for the fixed
input image assembly fixture.
