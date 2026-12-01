# Alpine userland provenance

The AArch64 and amd64 userland builders record the APK closures they resolve
from Alpine for the toolchain and command-line utilities. The receipts contain
each selected package's version, architecture, repository, archive SHA-256,
declared license, and Alpine recipe and commit when present. They also record
the path and SHA-256 of each regular file in the APK.

| Closure | Packages requested | Receipt under `/usr/share/vinix/provenance` | Image manifest field |
| --- | --- | --- | --- |
| AArch64 toolchain | `build-base vim btop` | `alpine-toolchain.json` | `alpine_toolchain` |
| amd64 toolchain | `build-base` | `alpine-toolchain.json` | `alpine_toolchain` |
| AArch64 utilities | `zsh vim btop` | `alpine-utilities.json` | `alpine_utilities` |
| amd64 utilities | `zsh vim btop libuuid` | `alpine-utilities.json` | `alpine_utilities` |

AArch64's compact desktop takes the toolchain receipt from `alpine-devtools.tar`
and the utilities receipt from the same sysroot as Zsh. The full AArch64
desktop takes both through the full userland and can take the devtools archive
as a fallback for GCC. The amd64 desktop builds its userland with the toolchain
enabled. The userland builders emit the toolchain receipt when
`VINIX_ALPINE_DEVTOOLS=1`.

Rebuild the cached AArch64 userland with
`./scripts/build-userland-aarch64.sh` to add both receipts to the default
release inputs. Older build caches and published manifests still work. The
manifest includes a field for each receipt present in the finished image.

The image verifier recomputes each receipt's digest and reports regular
files whose paths and SHA-256 match the final boot archive. The same package
can occur in both closures. The paths omitted from a match list include files
trimmed for image size, files replaced by overlays or the rebuilt musl loader,
and paths stored as links. Coverage is limited to these two APK closures and
the separately recorded network tools closure. The Alpine minirootfs,
additional overlays and upstream signature verification remain outside this
receipt format. [Verify the ISO and its inventory](release-management.md#verify-an-image-and-its-inventory)

## Verification

Both userland build scripts completed with development tools enabled. The
AArch64 run disabled the optional runtime overlays. The builds used source
revision `b7a4e80873d09b6a1d030938a2350534a82dec16` with the provenance
changes in this commit applied. The archived and staged receipts were
byte-identical.

The image manifest tool recorded and verified ISO fixtures containing
7,324 AArch64 and 7,206 x86_64 initramfs entries from those builds. The
fixtures omitted the bundled Codex payload. Repeating each capture returned
the same bytes, including both receipt digests. Both manifests matched
`make` and `btop` from the APK payloads. A compact AArch64 fixture also
verified 898 entries, matched GCC and Zsh, and excluded the overwritten
`make` and omitted Vim and `btop` paths from its match lists.

The V receipt and image manifest tests passed. The verifier accepted two
manifests from earlier release builds and two earlier network-only fixture
manifests without regeneration. This qualification covered archive assembly
and ISO inventory verification.

The complete retained evidence is at
`~/.local/state/vinix/section18-alpine-userland.Pi9tSd`. The adjacent
`section18-alpine-userland.Pi9tSd.inventory.json` was recorded and verified
with `tests/packages/wine-workspace-archive.v`. Its SHA-256 is
`33a80a5939dbcc24605bd84e1004b1a7d2ab9bdd0d216d2c874aef3b4febaf60`.
