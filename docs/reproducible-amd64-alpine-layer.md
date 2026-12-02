# Reproducible AMD64 Alpine userland

`scripts/build-userland-amd64.sh --alpine-only` produces `alpine-base.tar`
from the same Alpine staging step the AMD64 desktop build uses. The layer
includes BusyBox, musl, Zsh, Vim, btop, libuuid, the pinned Oh My Zsh
revision, and Vinix's init and shell demo. `VINIX_ALPINE_DEVTOOLS=1` also
includes the Alpine C and C++ toolchain used by the desktop build.

Use the same source revision, host tools, cached inputs and epoch for
both builds. Put the pinned minirootfs in the build directory. Put the
Alpine indexes, their resolved APKs and the pinned Oh My Zsh archive in
its `downloads` subdirectory. An ordinary build can fetch missing
inputs from the configured sources.

```sh
revision=$(git rev-parse HEAD)
export SOURCE_DATE_EPOCH=$(git show -s --format=%ct "$revision")
VINIX_ALPINE_DEVTOOLS=1 VINIX_AMD64_USERLAND_BUILD_DIR=/path/to/build \
    scripts/build-userland-amd64.sh --alpine-only
```

To capture the same layer during the full build, set
`VINIX_AMD64_ALPINE_ARCHIVE` to an archive path outside the staging tree
and run the builder without `--alpine-only`. The builder publishes the
layer before adding Vinix's native overlays. The archive uses sorted
USTAR members, root ownership and the requested epoch. File modes,
symbolic links and hard links come from the stage. A rename publishes
the completed archive at its destination.

## Verify two independent builds

```sh
v -cc cc -path '@vlib|@vmodules|build-support' \
    run tests/devtools-reproducibility/main.v --amd64-base \
    /path/to/new-state "$PWD" "$revision" /path/to/cached-build
```

The fixture starts with empty output and compiler directories and two
separate copies of the tracked build sources and pinned inputs. It
disables downloads and varies the workspace path, input timestamps,
time zone and umask. It compares the archives byte for byte and checks
the x86-64 executable headers, init and `/tmp` modes, GCC hard link,
archive timestamps and ownership, and Alpine provenance receipts against
the retained inputs. A rejected epoch must preserve the previous
archive at the destination.

## Qualification result

On December 2, 2026, the fixture passed at source revision
`74745d00cdc409f7cbde14f090dec36ed9e49157` and epoch `1796193635` on
Apple Silicon macOS with V 0.5.2 `edda834`, Apple Clang 21.0.0 and
bsdtar 3.5.3. Each archive contained 7,152 entries and 305,295,360
bytes, with SHA-256
`048cab7ee463876dfaa6122398e210d08783c6ddbde78ef5e3aa5100b12bf1bb`.
The receipts identify 15 minirootfs packages, 23 toolchain APKs and
12 utilities APKs. BSD tar extracted the selected executables and
preserved the GCC hard link and the init script bytes.

The shared archive unit tests passed. The existing AArch64 fixture,
run against its qualified source revision, produced the same archive
digest recorded in the [AArch64 devtools report](reproducible-devtools-layer.md).

Both complete AMD64 outputs, pinned inputs, tracked build sources and
logs are retained at
`~/.local/state/vinix/section18-amd64-alpine-reproducibility-74745d00c/amd64-alpine-reproducibility.tar.zst`
with SHA-256
`1676f389555f6ed92e3ae17d68d8d123d6e7487898dc4a56421b2a0360da4dff`.
The repository archive checker compared the decoded archive with the
complete evidence directory. Use `zstd --long=29` to decode the bundle.

The full initramfs and desktop ISO incorporate additional compiled
components and overlays. The [ISO assembly report](reproducible-iso-assembly.md)
records the fixed-input assembly checks.
