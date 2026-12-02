# Reproducible AArch64 devtools layer

The AArch64 userland builder can reproduce `alpine-devtools.tar`, the
Alpine layer that ships GCC, Vim and btop in compact desktop images.
Use the same source revision, host toolchain, cached Alpine repository
indexes and APKs, and `SOURCE_DATE_EPOCH` for each build.

```sh
revision=$(git rev-parse HEAD)
export SOURCE_DATE_EPOCH=$(git show -s --format=%ct "$revision")
VINIX_ALPINE_DEVTOOLS=1 VINIX_AARCH64_USERLAND_BUILD_DIR=/path/to/build \
    scripts/build-userland-aarch64.sh --devtools-only
```

Place the two cached Alpine indexes and their referenced APKs in the
build directory's `downloads` subdirectory. Record their SHA-256
digests before relying on a replay. The builder resolves the packages
against those indexes and embeds the package and file provenance
receipt in the archive. A missing cache input can cause an ordinary
build to fetch from the configured mirror.

The same stage runs during the full userland build. In fixed-epoch mode,
it uses a consistent umask, writes USTAR members in stable path order,
and records root ownership and the source date. It keeps the staged
modes, file bytes, symbolic links and hard links. The archive is
published with one rename after the writer has closed it. An unset
`SOURCE_DATE_EPOCH` selects the host tar writer.

## Verify independent production builds

```sh
v -cc cc -path '@vlib|@vmodules|build-support' \
    run tests/devtools-reproducibility/main.v \
    /path/to/new-state "$PWD" "$revision" /path/to/alpine/downloads
```

The fixture extracts the specified Git revision twice and starts with
empty staging trees and separate V work directories. It copies and hashes
the cached APKs and indexes, disables downloads, and varies the source
paths, input timestamps, time zone and caller umask. It compares the two
complete archives byte for byte. It also checks the AArch64 executable
headers, archive ownership and timestamps, and the embedded receipt's APK
digests. An invalid epoch must leave the previous archive intact.

On December 2, 2026 the fixture passed at production source revision
`f3e0c6344c207cfc07589ba1199f330b14c33096` and epoch `1796189793`
with V 0.5.2 `951e940` and bsdtar 3.5.3 on Apple Silicon macOS.
Each archive contains 4,292 members and a receipt for 29 Alpine packages.
Both archives were 270,182,400 bytes with SHA-256
`4d9aa135faa52587a5ab9483da36c7f81fcd59b79374acce46778f6b4c010d4b`.
The desktop's tar command extracted GCC, Vim and btop and preserved
the GCC hard link. The archive unit tests and unset-epoch host tar
control also passed.

The checked evidence contains both exact outputs, pinned APKs and
indexes, source inputs and logs. It is stored at
`~/.local/state/vinix/section18-devtools-reproducibility-f3e0c6344/devtools-reproducibility.tar.zst`
with SHA-256
`fe0d4e2a1b47682e892eab93cfe8f29b0a3493d2332b7284244d9027c8482dd0`.
The repository archive checker matched the decoded archive to the full
evidence tree. Use `zstd --long=29` to decode it.

The full initramfs, other userland layers and the finished ISO have
additional build inputs. [Fixed-input ISO assembly](reproducible-iso-assembly.md)
