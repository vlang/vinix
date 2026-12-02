# Alpine userland provenance

## Base minirootfs

Both userland builders stage `/usr/share/vinix/provenance/alpine-minirootfs.json`
from the pinned Alpine minirootfs archive. The receipt records the archive name,
SHA-256 and public download URL, plus the installed database's package names,
versions, architectures, declared licenses and available aports origins and
commits. It inventories the original archive's regular files by path and SHA-256.
The existing builders compare the archive to their SHA-256 pin before extraction,
and the recorder checks the pin before and after reading the archive.
[Alpine AArch64 archives](https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/aarch64/) · [Alpine x86-64 archives](https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/x86_64/)

The ISO manifest's `alpine_minirootfs` field binds the receipt by SHA-256.
Its `matching_files` contains regular files whose paths and contents still
match the base archive. The package list describes the original input and
can include files or packages that later stages omit or replace. Links,
the rebuilt musl loader and regenerated account files can fall outside the
matches. The compact AArch64 desktop takes the receipt from the same base
archive as BusyBox. A fresh AArch64 userland build adds the receipt to the
cached base archive. Verification of earlier releases uses their existing
manifest format with the field omitted.

### Nested desktop disk

The AArch64 nested desktop builder publishes a raw FAT image. The initramfs at
`/boot/initramfs.tar` on that disk includes the same
`/usr/share/vinix/provenance/alpine-minirootfs.json` receipt. The builder records
the receipt from the exact private archive copy it extracts. The default pin
accepts a relocated or renamed copy of Alpine 3.21.7. For another named Alpine
AArch64 minirootfs archive, set `VINIX_ALPINE_MINIROOTFS` and `ALPINE_SHA256`.
`VINIX_ALPINE_MINIROOTFS_REPOSITORY` can supply its public repository URL through
the branch, such as `https://dl-cdn.alpinelinux.org/alpine/v3.21`.

The readback fixture builds the real disk from the archive, compares the
initramfs receipt with a fresh capture, and checks the matched Alpine files.

```sh
v -cc clang -path '@vlib|@vmodules|build-support' \
  run tests/qemu-nested/provenance.v ALPINE_ARCHIVE SHA256 NEW_STATE
```

## Alpine APK closures

The AArch64 and amd64 userland builders record the APK closures they resolve
from Alpine for the toolchain and command-line utilities. The receipts contain
each selected package's version, architecture, repository, archive SHA-256,
declared license, and Alpine recipe and commit when present. They also record
the path and SHA-256 of each regular file in the APK.

| Closure | Packages requested | Receipt under `/usr/share/vinix/provenance` | Image manifest field |
| --- | --- | --- | --- |
| AArch64 toolchain | `build-base vim btop` | `alpine-toolchain.json` | `alpine_toolchain` |
| amd64 toolchain | `build-base` | `alpine-toolchain.json` | `alpine_toolchain` |
| AArch64 developer tools | Native development overlay | `alpine-developer-tools.json` | `alpine_developer_tools` |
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
and paths stored as links. The toolchain, utilities and network tools closures
have their own receipts. Additional overlays and upstream signature
verification remain open. [Verify the ISO and its inventory](release-management.md#verify-an-image-and-its-inventory)

### AArch64 developer tools overlay

`scripts/build-developer-tools-aarch64.sh` stages its own Alpine v3.21
receipt. The closure covers CMake, GDB, Git, Bash, Radare2 and the other
native development tools with their resolved dependencies. Rebuild the
overlay and then the full userland to carry its receipt into a full AArch64
desktop ISO. Compact toolchain provenance continues to use `alpine_toolchain`.

`alpine_developer_tools` identifies original APK paths that still match the
final image. It records the selected archive, recipe and declared license
even when a path has moved. For example, staging moves GNU `grep` from
`/bin/grep` to `/usr/bin/grep`, whose digest appears in the image inventory.
The overlay's Ninja command alias and the locally built smoke controller
also have independent image inventory entries.

The fixture assembles an unbooted AArch64 ISO from the entire staged overlay
and checks it with the release manifest verifier.

```sh
v -cc clang -path '@vlib|@vmodules|.|build-support' \
  run tests/iso-developer-tools-provenance IMAGE_MANIFEST \
  build-aarch64-developer-tools/staging AARCH64_KERNEL NEW_STATE_DIR
```

## X11 and legacy GLX

The X11 builder for both architectures records two sets of APK inputs under
`/usr/share/vinix/provenance`. `alpine-x11.json` describes the main and
community packages selected from Alpine 3.21 for the X11 build and client
runtime. `alpine-x11-legacy-glx.json` describes the four Alpine 3.20 APKs
selected for the legacy software GLX runtime. Each receipt keeps the exact
archive digest, declared license, available aports metadata and regular
payload file digests.

An image that includes these receipts reports `alpine_x11` and
`alpine_x11_legacy_glx` independently. A match requires the original regular
path and the same contents in the final boot archive. For example, when
the legacy runtime replaces the newer `libGL.so.1.2.0`, only the legacy APK
matches that path. Build-only headers, pruned files, symlinks, relocated
libraries and source-built Xorg and Vinix bridge programs may fall outside
these matches. Upstream signature verification remains open.

Rebuild the X11 layer to add the receipts to its staging directory. A compact
AArch64 or amd64 desktop build that includes this layer copies the receipts
with its files. For full AArch64 images, rebuild the userland with the rebuilt
X11 layer so the full base archive carries both receipts. Earlier images and
manifests continue to work when the fields are absent.

After building the X11 layer, run the receipt and image verifier fixture.

```sh
v -cc cc -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc cc -path '@vlib|@vmodules|build-support' \
  run tests/iso-x11-provenance/main.v /tmp/vinix-image-manifest \
  aarch64 build-aarch64-x11/staging /path/to/new-state
```

Use `x86_64` and `build-amd64-x11/staging` to check amd64 staging. The
fixture embeds both receipts, `xauth` and the staged `libGL.so.1.2.0` in an
ISO and deliberately replaces `xclock` to exercise the content check.

## Ruby runtime

The AArch64 Ruby builder stages `/usr/share/vinix/provenance/alpine-ruby.json`
from the APKs selected for Ruby, Bundler, Rake and their packaged libraries.
The receipt gives each archive's SHA-256, declared license, available aports
metadata and regular payload file digests. When the full AArch64 userland
merges the staged Ruby runtime, it carries this receipt with the layer.

The ISO manifest's optional `alpine_ruby` field binds the receipt by SHA-256.
It reports regular files whose final path and contents match the source APK.
Rebuild the Ruby stage with `./scripts/build-ruby-aarch64.sh` before rebuilding
the full userland to add the receipt. Earlier manifests and images with no
Ruby receipt continue to verify.

```sh
v -cc cc -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc cc -path '@vlib|@vmodules|build-support' \
  run tests/iso-ruby-provenance/main.v /tmp/vinix-image-manifest \
  build-aarch64-ruby/staging /path/to/new-state
```

The fixture checks the staged Ruby and Rake files against their APK entries,
then replaces Rake in a small ISO and verifies the final match list.

## Go toolchain

The AArch64 Go builder stages `/usr/share/vinix/provenance/alpine-go.json`
from the selected Go compiler, standard library and dependency APKs. The
receipt records archive hashes, declared licenses, available aports metadata
and regular payload file digests. The full AArch64 userland carries the receipt
when it merges the Go stage.

The ISO manifest's optional `alpine_go` field binds the receipt and lists
regular paths whose final bytes match their source APK. Rebuild the Go stage
before rebuilding the full userland to include the receipt. Earlier manifests
continue to verify.

```sh
v -cc cc -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc cc -path '@vlib|@vmodules|build-support' \
  run tests/iso-go-provenance/main.v /tmp/vinix-image-manifest \
  build-aarch64-go/staging /path/to/new-state
```

The fixture checks the staged `go` and `gofmt` binaries against their APK,
then replaces `gofmt` in a small ISO and checks the final match list.

## OpenJDK runtime and toolchain

The AArch64 Java builder stages `/usr/share/vinix/provenance/alpine-java.json`
from the selected OpenJDK SDK, runtime and dependency APKs. The receipt records
archive SHA-256 digests, declared licenses, available Alpine aports metadata
and the digests of regular files in each APK. Rebuild the Java stage before
building the full AArch64 userland to carry the receipt with OpenJDK.

The optional `alpine_java` field in the ISO manifest binds the receipt by
SHA-256. Its match lists require the original regular path and bytes from the
APK. The staging step generates the Java trust store and command aliases.
Earlier images and their recorded manifests continue to verify.

```sh
v -cc cc -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc cc -path '@vlib|@vmodules|build-support' \
  run tests/iso-java-provenance/main.v /tmp/vinix-image-manifest \
  build-aarch64-java/staging /path/to/new-state
```

The fixture checks the staged `java` and `javac` binaries against their APKs,
then replaces `javac` in a small ISO and checks the final match list. It also
verifies an ISO carrying the old inventory format.

## Firefox ESR runtime

The Firefox staging scripts for AArch64 and x86-64 record the selected browser,
GTK, font, TLS and other dependency APKs in
`/usr/share/vinix/provenance/alpine-firefox.json`. The receipt includes each
archive's SHA-256, declared license, available Alpine aports metadata and
regular payload file digests.

The ISO manifest's optional `alpine_firefox` field binds the receipt by SHA-256
and lists APK payload files whose regular paths and bytes still match the
finished boot archive. Later overlays can replace dependencies, and Vinix's
Firefox preferences and policy are staged separately. Images with older
Firefox layers can still verify without a receipt.

Rebuild the Firefox layer and select `--with-firefox` to include the receipt
in the desktop image. When the full AArch64 desktop takes Firefox from an
existing base archive, rebuild that userland with `VINIX_WITH_FIREFOX=1`
after rebuilding the layer.

```sh
v -cc clang -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc clang -path '@vlib|@vmodules|build-support' \
  run tests/iso-firefox-provenance /tmp/vinix-image-manifest \
  aarch64 build-aarch64-firefox/staging /path/to/new-state
```

Use `x86_64` and `build-amd64-firefox/staging` for x86-64. The fixture
compares the staged Firefox executable and application configuration to
the APK, then verifies an ISO with a replacement configuration.

## Python runtime

The shared Python stage records the Alpine APKs selected for CPython,
its standard library and the libraries staged alongside it. The receipt at
`/usr/share/vinix/provenance/alpine-python.json` gives each archive's digest,
declared license, available Alpine recipe metadata and regular file digests.
The stage keeps the selected repository and archive names in
`resolved-packages.txt` beside its downloads for receipt replay.

The optional `alpine_python` image manifest field binds the receipt and
lists files that still match an APK at the original path. The unversioned
interpreter aliases and the generated V smoke controller have separate
origins. Rebuild the stage before using `--with-python` on either desktop
builder. Rebuild the full AArch64 userland too when the desktop gets Python
from the base archive. Earlier inventories still verify with the field
absent.

```sh
v -cc cc -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc cc -path '@vlib|@vmodules|build-support' \
  run tests/iso-python-provenance /tmp/vinix-image-manifest \
  aarch64 build-aarch64-python/staging /path/to/new-state
```

Use `x86_64` and `build-amd64-python/staging` for x86-64. The fixture checks
the ELF architecture and hashes of the staged interpreter and its library,
then builds an ISO with the interpreter and a deliberately replaced library.
It verifies the matching-file list and repeats capture to check identical
manifest output.

## Chromium runtime

The AArch64 Chromium builder records every selected Alpine APK, including
Chromium, SwiftShader and the runtime dependencies, in
`/usr/share/vinix/provenance/alpine-chromium.json`. It keeps the selection in
`packages` beside the download directory for receipt replay. The ISO
manifest's optional `alpine_chromium` field records the receipt SHA-256 and
lists the installed regular files whose paths and bytes match the archives.
The desktop builder rewrites the browser's ELF interpreter and copies its
private libraries to a separate directory. The rewritten executable and
relocated library paths fall outside the byte matches. The Vinix launcher
and policy have separate origins. Earlier image inventories still verify.

Rebuild the layer with `./scripts/build-chromium-aarch64.sh` and pass
`--with-chromium` to the AArch64 desktop builder to include the receipt.

```sh
v -cc clang -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc clang -path '@vlib|@vmodules|build-support' \
  run tests/iso-chromium-provenance /tmp/vinix-image-manifest \
  build-aarch64-chromium/staging /path/to/new-state
```

The fixture verifies the executable and resource pack against their staged
APK receipt, then applies the desktop interpreter rewrite in a test ISO.
The manifest inventories the patched executable and matches the resource
pack to its APK.

## LibreOffice runtime

The AArch64 LibreOffice staging script records the selected Writer, Calc,
GTK plugin, fonts and dependency APKs in
`/usr/share/vinix/provenance/alpine-libreoffice.json`. The `packages`
selection and downloaded APKs can reproduce the receipt. The optional
`alpine_libreoffice` field in the ISO manifest records package hashes,
declared licenses and installed files that match the original paths and
bytes. The desktop merges LibreOffice before the shared X11 and Firefox layers,
so a later package can replace a shared dependency. The manifest inventories
the final file and omits the old package's match for that path.

Rebuild the runtime with `./scripts/build-libreoffice-aarch64.sh` and pass
`--with-libreoffice` to the AArch64 desktop builder to include the receipt.

```sh
v -cc clang -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc clang -path '@vlib|@vmodules|build-support' \
  run tests/iso-libreoffice-provenance /tmp/vinix-image-manifest \
  build-aarch64-libreoffice/staging /path/to/new-state
```

The fixture verifies the AArch64 main executable, license notice, a Writer
library and the GTK 3 plugin against the staged receipt. It assembles a small
ISO and checks those APK matches again after replacing a shared dependency.

## Nested QEMU system emulator

The AArch64 QEMU system stage records the selected `qemu-system-aarch64`,
`qemu-img`, X11 and dependency APKs in
`/usr/share/vinix/provenance/alpine-qemu-system.json`. The stage retains the
`packages` selection and APK archives for receipt replay. The ISO manifest's
optional `alpine_qemu_system` field binds the receipt and identifies final
regular files at the same paths with matching bytes. The build copies UEFI
firmware from the host and builds the Vinix VNC client separately. Firmware
and the VNC client appear in the regular image inventory.

Rebuild with `./scripts/build-qemu-system-aarch64.sh` and pass
`--with-qemu-system` to the AArch64 desktop builder to include the receipt.
Earlier images and manifests continue to verify with this field absent.

```sh
v -cc clang -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc clang -path '@vlib|@vmodules|.|build-support' \
  run tests/iso-qemu-system-provenance /tmp/vinix-image-manifest \
  build-aarch64-qemu-system/staging /path/to/new-state
```

The ISO fixture checks both AArch64 executables and the original X11 library
against their APKs. It replaces the shared library to exercise the final
match list and checks the copied firmware's image digest.

## QEMU user-mode translators

The AArch64 x86 translation stage records the native `qemu-x86_64` and
`qemu-i386` APKs in `/usr/share/vinix/provenance/alpine-qemu-user.json`. The
receipt names each archive, version, SHA-256, declared license, and available
Alpine recipe metadata. The builder retains the `translator-packages`
selection next to its architecture-prefixed download cache for replay.

Run `./scripts/build-x86-translation-aarch64.sh --translator-only` to build
the translation layer. The AArch64 desktop builder includes the receipt
with `--with-x86-translation`. Its optional `alpine_qemu_user` manifest field
lists final files whose paths and bytes match the recorded APK payloads.
Vinix launchers and an executable supplied by a later overlay have their
own digests in the image inventory. Earlier images verify with the field
absent.

```sh
v -cc clang -path '@vlib|@vmodules|.|build-support' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest
v -cc clang -path '@vlib|@vmodules|.|build-support' \
  run tests/iso-qemu-user-provenance /tmp/vinix-image-manifest \
  build-aarch64-x86-translation/staging /path/to/new-state
```

## TinyCC in the V compiler layer

The AArch64 and amd64 V compiler stages record their four pinned Alpine v3.24
APKs in `/usr/share/vinix/provenance/alpine-tcc.json`. Each record includes
the selected version, archive SHA-256, declared license and available Alpine
recipe metadata. The builders retain the selection as `tcc-packages` beside
the downloaded APKs for receipt replay.

The image manifest's optional `alpine_tcc` field binds the receipt and lists
regular files at their original paths whose bytes match the APKs. Vinix
patches the packaged `stddef.h` for musl compatibility, so the changed header
appears in the regular image inventory outside the APK match list. The V
compiler is built separately from its selected V source revision.

Rebuild the V layer with `./scripts/build-v-aarch64.sh` or
`./scripts/build-v-amd64.sh`, then include it in the desktop build. Earlier
images and manifests verify with the field absent. The fixture uses the
staged executable, libraries, and both an unchanged and a patched header.

```sh
v -cc clang -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc clang -path '@vlib|@vmodules|build-support' \
  run tests/iso-tcc-provenance /tmp/vinix-image-manifest \
  aarch64 build-aarch64-v/staging /path/to/new-state
```

Use `x86_64` and `build-amd64-v/staging` for the amd64 layer.

## Hyprland runtime

The AArch64 Hyprland stage records the selected Alpine APKs for Hyprland,
foot, fonts, cursors, keyboard layouts, software rendering and their runtime
dependencies in `/usr/share/vinix/provenance/alpine-hyprland.json`. The stage
retains `runtime-packages.txt` and the downloaded APKs. The receipt records
each archive's SHA-256, declared license and available Alpine recipe metadata.

The image manifest's optional `alpine_hyprland` field binds the receipt and
lists regular files whose original paths and bytes match the selected APKs.
Vinix replaces the Aquamarine library with its rebuilt framebuffer backend
at the same path, so the replacement has an image digest outside the APK
match list. Materialized library aliases and the software renderer copied
to a private directory may also fall outside that match list.

Rebuild with `./scripts/build-hyprland-aarch64.sh`, then build the full
AArch64 desktop image with the staged Hyprland layer. Earlier images and
manifests verify with the field absent. The fixture checks the staged
Hyprland and foot executables and the rebuilt Aquamarine library.

```sh
v -cc clang -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc clang -path '@vlib|@vmodules|build-support' \
  run tests/iso-hyprland-provenance /tmp/vinix-image-manifest \
  build-aarch64-hyprland/staging /path/to/new-state
```

## Docker runtime and offline smoke image

The AArch64 Docker builder records its runtime APK closure and the Alpine
`busybox-static` input to its offline smoke image in
`/usr/share/vinix/provenance/alpine-docker.json`. The receipt records each
archive's SHA-256, declared license and available Alpine recipe metadata.
The build directory retains both resolver selections, their combined
selection and the downloaded APKs.

An image that includes this Docker stage carries the optional `alpine_docker`
manifest field. It binds the receipt and lists regular files whose original
paths and bytes match the APKs. The Vinix launcher and generated offline tar
have separate image digests. The qualification fixture also verifies that
`bin/busybox` inside that tar matches the original APK's `bin/busybox.static`.
The dedicated Docker guest fixture consumes this stage. Earlier stages and
image manifests remain usable without the receipt.

```sh
./scripts/build-docker-aarch64.sh
v -cc clang -path '@vlib|@vmodules|.|build-support|tools/accounts' \
  -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
v -cc clang -path '@vlib|@vmodules|build-support' \
  run tests/iso-docker-provenance /tmp/vinix-image-manifest \
  build-aarch64-docker/staging /path/to/new-state
```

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

### Base minirootfs verification

The recorder checked the existing 3.21.7 archive pin for each architecture
and recorded 15 installed packages and 88 regular paths in each receipt.
The ISO fixture for each architecture verified an unchanged BusyBox binary
and excluded the account file replaced by the fixture and the shell alias.
The earlier compact AArch64 fixture also verified with its original manifest.
Focused unit tests refused modified archive bytes, malformed metadata,
duplicate regular paths and architecture mismatches. The ISO checks used small
fixture images containing files from the real archives.

The fixture runs used source revision `715e1a4c2` with the minirootfs patch
applied. The source patch, pinned archives, fixture images and manifests,
and verification logs are in
`~/.local/state/vinix/section18-alpine-minirootfs.GD7rr9`. The verified adjacent
`.inventory.json` has SHA-256
`ca72e318d4df8f99243c7479d567567a6430892749ffb70a20764ee23ecd9bfd`.

### Nested desktop disk verification

The AArch64 nested desktop builder in `2db327216` recorded 15 packages from
the pinned Alpine 3.21.7 archive. Readback from its FAT image verified the
exact receipt and all 88 regular Alpine paths, including BusyBox and the
installed package database. The fixture also verified the init and desktop
executables, the Activity Monitor alias and the fixed resolution. A renamed
copy of the default archive produced the same receipt. A changed archive was
refused before image publication, and both build paths cleaned scratch
directories whose paths contained spaces.

The two native receipt tests and the ARM, x86 and sanitizer guest image tool
profiles passed. Two isolated AArch64 HVF boots produced byte-identical
1024×768 first-run frames. The boot of the readback-qualified disk left its
SHA-256 unchanged.

The verified archive matches the complete retained workspace, including the
pinned inputs, builder and readback logs, FAT images, and serial logs and
frames. It is `~/.local/state/vinix/section18-nested-desktop-alpine.27O0dr.tar.gz`
with SHA-256 `c8c8518ce46c00d7242c9b6db46ecdf2846461b56ba8d46404ac10e83645ad95`.

### X11 verification

Both production X11 builders completed in isolated staging directories with
revision `2ee9e6dc4`'s changes. Each architecture staged receipts for 123
Alpine 3.21 packages and four Alpine 3.20 packages. Replaying receipt capture
from the retained selections and APKs produced identical receipt bytes.

Both small ISO fixtures verified from revision `2ee9e6dc4`. Their manifests
matched `xauth` to Alpine 3.21, matched `libGL.so.1.2.0` to Alpine 3.20, and
excluded the replaced `xclock` and the newer `libGL.so.1.2.0`. Repeating
manifest capture gave identical bytes. Three V test files passed. Earlier
manifests for the 898-entry AArch64 and 7,206-entry x86-64 image fixtures
also verified unchanged.

The retained evidence is at `~/.local/state/vinix/section18-x11-provenance.Ov2AWn`.
It includes the selected archives, receipts, test ISOs, source patch and
build logs. Its verified adjacent `.inventory.json` has SHA-256
`bf26c9f7350422d4d32e617c692d9de830e49b0adb8dbfc24302450a8a268902`.

### Ruby runtime verification

The production Ruby staging script from `e583dc83f` recorded 17 cached
Alpine 3.21 APKs for AArch64. Replaying receipt capture from those selected
archives produced identical receipt bytes. The fixture matched both staged
executables, then verified an ISO containing the original Ruby binary and
a replaced Rake. The final match list included Ruby and omitted Rake.
Repeated manifest capture returned identical bytes.

Three V test files passed. The previous 898-entry AArch64 and 7,206-entry
x86-64 image fixture manifests also verified unchanged. This qualification
covered the Ruby staging script and a small ISO fixture. A production
desktop ISO rebuild remains open.

The complete stage, selected APKs, fixture ISO, source patch and logs are
under `~/.local/state/vinix/section18-ruby-provenance`. The retained
`ruby-overlay-proof.tar.gz` matched its original workspace and has SHA-256
`91fca1cd908e6d38b5e4d8ee04b0778f30eb05d85cc4a01583f5289be82050e8`.
Its verified adjacent inventory receipt has SHA-256
`17ce6bc51157c9a0f0f44313abf1480b025b6274758e6deeb939b19e6db52cb9`.

### Go toolchain verification

The production AArch64 builder at `22e08bf16` staged Go 1.23.9 and recorded
nine selected Alpine v3.21 APKs. Replaying the receipt from those archives
produced identical bytes. The three-entry ISO fixture matched the original
`go` binary to its APK, omitted the altered `gofmt` from its match list, and
produced identical manifest bytes on consecutive captures.

Three V test files passed. Earlier 898-entry AArch64 and 7,206-entry x86-64
fixture manifests also verified. The run qualifies Go staging and the small
ISO used for the manifest check.

The complete stage, APKs, fixture ISO, source patch and logs are in
`~/.local/state/vinix/section18-go-provenance/go-overlay-proof.tar.zst`.
The restored workspace matched all 5,997 paths, file bytes, types, modes,
link targets, and the `ld.gold` hard-link group. The archive has SHA-256
`2291e9fb609cf1d21d1c76c1b44c9e0349c23bfe3f0189949c8011aef5c33e87`.
The verified adjacent inventory receipt has SHA-256
`d8cc5a6a5f8957e41d8547339ebe57948cb629ef1a045990190f54d530782548`.

### OpenJDK verification

The AArch64 Java builder at `525491274` staged OpenJDK 25.0.5.1 and recorded
33 Alpine v3.24 APKs. Replaying the receipt from the retained archives yielded
identical bytes. The three-entry ISO fixture attributed the original `java`
launcher and excluded the replaced `javac` from the matches. Repeated captures
produced identical manifests. The two-entry fixture and earlier AArch64 and
amd64 ISO manifests verified with the OpenJDK receipt absent. Four native V
test files passed.

The stage, APK inputs, fixture ISOs, source revision and logs are in
`~/.local/state/vinix/section18-openjdk-provenance.bsPNGB`. The replayed OpenJDK
receipt has SHA-256
`281330415271ab46f0b3f1d377e993df43520034095130b4cd85e110d7df0d84`.
The checked sibling `.inventory.json` covers the complete retained workspace.
Its SHA-256 is
`98dd9bc3b9a594c8d02be8d352c59cdd209b95a6156bf4307c9ec72db4ef874f`.

### Firefox ESR verification

The production staging scripts with revision `fa4e55a77` recorded the
Alpine v3.22 Firefox ESR 140.11.0 closure from 124 AArch64 APKs and
125 x86-64 APKs. Replaying each receipt from its input archives produced
identical bytes, and both builders reused their completed staging caches.

The fixture ISO for each architecture matched the original Firefox
executable to its APK and excluded the replaced `application.ini` from
the match list. Both produced identical manifests on repeat capture.
Four native V test files passed, and the previously retained AArch64
and x86-64 musl fixtures verified with their original manifests.

The retained workspace `~/.local/state/vinix/section18-firefox-provenance.vJWy5L`
contains both production stages, source APKs and indexes, fixture ISOs,
source revision and test logs. The sibling inventory was recorded and
checked against the complete workspace. Its SHA-256 is
`e5cb251e8ef4eb0c31b0a033eaa26e6c222a48df703e6e6f3e093ea7605570ec`.

### Python runtime verification

The production staging scripts with revision `678207168` recorded 15 APKs
per architecture from Alpine v3.21, including CPython `3.12.14-r0` on
AArch64 and `3.12.16-r0` on x86-64. Independent replay from the input
archives produced byte-identical receipts. The stage builds and ISO
checks ran on the workstation, with the interpreter inspected as data.

Both unbooted fixture ISOs matched `/usr/bin/python3.12` to its APK and
excluded the deliberately replaced library. Each manifest was identical
on repeat capture and passed verification. All four native receipt and
image manifest test files passed. The earlier Firefox fixture manifests
verified on both architectures.

The stage outputs, source archives, SDK pins, source revision, fixture
ISOs and test logs are in
`~/.local/state/vinix/section18-cpython-provenance.3qHjta`. The sibling
inventory was recorded and checked against the retained workspace. Its
SHA-256 is
`7382c3e364963b0166272c1a2fdaa59d133178e6cc36495d78610e940f5b9f6e`.

### Chromium runtime verification

The production AArch64 stage with revision `f68240807` resolved and
recorded 182 APKs from Alpine v3.21. The captured digest for Chromium
`136.0.7103.113-r0` matched the archive, which declares `BSD-3-Clause`.
Replaying the receipt from the downloaded APKs produced identical bytes.
The builder reused the completed stage on a repeat invocation.
[Alpine Chromium package](https://pkgs.alpinelinux.org/package/v3.21/community/aarch64/chromium)

The unbooted ISO fixture reproduced the desktop's ELF interpreter rewrite.
The manifest recorded the rewritten executable's digest and attributed the
unchanged resource pack to the Chromium APK. Repeat captures were identical
and passed verification. All six native V test files passed, and the older
AArch64 and x86-64 Python fixture manifests still verified.

The production stage, input APKs and indexes, fixture ISOs and logs are in
`~/.local/state/vinix/section18-chromium-provenance.9rDYTS`. The checked
sibling `.inventory.json` covers the complete retained workspace. Its
SHA-256 is
`de5a3e4df04889bd8cdab74535bef835019514a8e4220840539675e6490f91ec`.

### LibreOffice runtime verification

The AArch64 production stage at `ed354e595` recorded 281 source APKs from
Alpine v3.22. The manifest's Writer `25.2.5.2-r0` hash matched the downloaded
APK and its declared license was `MPL-2.0`. Replaying the receipt from the
downloaded archives produced identical bytes, and a repeat production run
reused the cached stage.
[Alpine LibreOffice Writer package](https://pkgs.alpinelinux.org/package/v3.22/community/aarch64/libreoffice-writer)

The unbooted ISO fixture matched the program binary, license notice, Writer
library and GTK 3 plugin to their APKs. It excluded the deliberately replaced
Python interpreter from the match list. Repeat manifests were identical.
All four native receipt and image manifest test files passed, and older
AArch64 and x86-64 Python fixture manifests still verified.

The production stage, source APKs and indexes, ISO fixtures and logs are
retained in `~/.local/state/vinix/section18-libreoffice-provenance.kEhhdH`.
The verified sibling `.inventory.json` has SHA-256
`2deaca08e322446f2586fea21b76aeacd4fadc15ac89165ee0455c78a80d659b`.

### Nested QEMU system verification

The production AArch64 stage at `2fd671bcd` recorded 56 Alpine v3.21 APKs.
The emulator and image tool were both `9.1.2-r1`, and the emulator's APK
declared `GPL-2.0-only AND LGPL-2.1-only`. Replaying the receipt from the
selected archives and rerunning the staging script produced identical bytes.

The unbooted ISO matched both executables to their APKs, omitted the replaced
X11 library from the matches, and inventoried the host firmware at its
staged digest. Consecutive captures returned identical manifests. All four
native test files passed, and earlier AArch64 and x86-64 manifests verified.

The production stage, source APKs, firmware input pins, fixture ISOs and
logs are retained in `~/.local/state/vinix/section18-qemu-prov.ymdQKW`.
The verified sibling `.inventory.json` has SHA-256
`8a78d18c4b77fde69d860541eb577d348a6ef36cb70def9f52c3aaacdd780ed3`.

### QEMU user translator verification

The production `--translator-only` builder at `5e2a6e5d8` recorded two Alpine
v3.21 `9.1.2-r1` APKs. Both declared `GPL-2.0-only AND LGPL-2.1-only` and
named the Alpine recipe commit. Rebuilding with the verified APK and index
cache reproduced the receipt, both translators, the launchers, and the
translated smoke fixture byte for byte.

Two unbooted ISO fixtures passed the production manifest verifier. The first
matched both AArch64 translator executables to their APKs. The second
retained the i386 match and independently inventoried the substituted x86-64
executable. Both captured the launcher digests and produced identical
manifests on repeat capture. All four native receipt and manifest test files
passed, and earlier AArch64 and x86-64 manifests verified.

The archive matched the complete retained workspace, including package
inputs, both builds and the ISO fixtures. It is
`~/.local/state/vinix/section18-qemu-user-provenance.FcGprb.tar.gz` with
SHA-256 `3f3666b6d6d6ef69a1ea9f03a3a123f52ebd81dde9bd5130de950dabcc245c42`.

### TinyCC verification

Both production V layers built with the provenance implementation at
`de21d9729`, using V source `edda834b9`. The builders verified four pinned
Alpine v3.24 community APKs per architecture. The packages were
`0.9.27_git20250619-r1` and declared `LGPL-2.1-or-later`. Receipt replay from
the retained archives reproduced the staged bytes for both architectures.
The x86-64 build used a private copy of the retained Alpine sysroot with
`libdl.a` and `libatomic.a` restored from its cached packages.

Each unbooted ISO attributed the staged executable, header and libraries to
their four original APKs. Both inventories recorded the staged digest of
the patched `stddef.h` outside the APK matches. Repeat captures were
identical. The fixture rejected an architecture mismatch, all four native
test files passed, and earlier manifests verified on both architectures.

The production stages, pinned APKs, replayed receipts, ISO fixtures and
logs are retained in `~/.local/state/vinix/section18-tcc-provenance.IGMnx3`.
The verified sibling `.inventory.json` has SHA-256
`6c84e89f627dc4fbb69f669ed4350dc54b9fea9e120f7b257c402294a6aa8ab3`.

### Hyprland verification

The production AArch64 builder at `a81786b60` staged 147 Alpine edge APKs
and rebuilt its patched Aquamarine backend. The Hyprland `0.54.3-r0` APK
declared `BSD-3-Clause` and recorded its Alpine recipe commit. Replaying
the receipt directly from the downloaded APKs and rerunning the builder
with those cached archives produced identical receipt bytes.
[Alpine Hyprland package](https://pkgs.alpinelinux.org/package/edge/community/aarch64/hyprland)

The unbooted ISO fixture matched `Hyprland` and `foot` to their APKs. The
same inventory recorded the rebuilt Aquamarine binary at its staged digest
without attributing it to the Alpine APK. Repeat captures returned identical
manifests. All four native receipt and image manifest test files passed,
and the verifier accepted earlier AArch64 and x86-64 ISO manifests.

The stage, source archives, compiler logs and ISO evidence are retained in
`~/.local/state/vinix/section18-hyprland-provenance.obV5vt`. The verified
sibling `.inventory.json` has SHA-256
`b2114f13f580805aa601c60efec53034cf5b1fb44974b2e60ea6f41941cccbe9`.

### Docker runtime verification

The AArch64 production builder at `3735133d5` staged 14 Alpine v3.21
runtime APKs and the `busybox-static` APK for its offline smoke image.
Docker Engine `27.3.1-r5` declared `Apache-2.0`, and BusyBox
`1.37.0-r15` declared `GPL-2.0-only`. Both recorded their Alpine recipe
commits. A second build from the pinned indexes and APKs reproduced the
receipt, staged executables and offline tar byte for byte.

The unbooted ISO fixture matched the exact engine, CLI, containerd, runc
shim and runc binaries to their APKs. It verified the nested BusyBox bytes
and the separate image digests for the generated tar and Vinix launcher.
Repeat captures returned identical manifests. All four native receipt and
image manifest test files passed. Earlier manifests from both architectures
also verified.

The archive matches the complete retained workspace, including both builds,
source archives, and ISO evidence. It is
`~/.local/state/vinix/section18-docker-provenance.y2kr3S.tar.gz` with
SHA-256 `9a8aa7e85e832348388597b66f261e27508d48109198c0a685547697f4ce4489`.
