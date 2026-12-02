# Release channels, provenance and maintenance

Vinix is pre-alpha. Stable is the default download channel. The release driver
boot-tests each image by default. Preview is for testing a particular image before
it is offered through the stable channel. Both channels use the same build
and staging procedure.

| Channel | Release tag | Where to get it |
| --- | --- | --- |
| Stable | `iso-YYYY-MM-DD` | GitHub's latest release and the desktop's stable-release notice |
| Preview | `iso-preview-YYYY-MM-DD` | The specific prerelease in the GitHub release list |
| Nightly | `nightly-YYYY-MM-DD` | The automated development build in the GitHub release list |

A second release on the same date adds `-2`, then `-3`. Preview users check
the release list for new previews. The desktop checks the stable channel.
The source commit and architecture in a release's inventory identify the build
for support requests.

## Prepare a release

Read the complete source comparison with the previous release and write the
required change summary. [Repository release rules](../AGENTS.md#iso-releases)

Record any changed disk layout, required firmware or settings, or data and
application migration steps. Give the old and new versions and the steps to
recover from a failed migration. Include those steps through
`--migration-notes=FILE`. Every release also includes the general backup and
recovery guidance.

```sh
./scripts/deploy-iso.sh --prepare-only --channel=stable --tag=iso-YYYY-MM-DD \
    --whats-new=changes.md
./scripts/deploy-iso.sh --verify-prepared=iso-YYYY-MM-DD
```

Choose `--channel=preview` and an `iso-preview-YYYY-MM-DD` tag to prepare a
prerelease. The prepared handoff records the GitHub prerelease setting, tag,
commit, checksums, and notes. Keep the test logs and reviewed checksums with
the source revision in the release evidence store.
[Reviewed publication procedure](../tools/packages/SDK.md#release-image-configuration)

Add `--sign-with=KEY` during the build to produce `SHA256SUMS.sig`. `KEY`
can be an OpenSSH signing key or a public key whose private half is loaded
in the build operator's `ssh-agent`. A signed prepared handoff carries the
signature asset through review and publication with the other assets. The
publication step uses the handoff's existing signature and requires no access
to the private key. [OpenSSH signing options](https://man.openbsd.org/ssh-keygen)

## Verify an image and its inventory

Download the ISO, its `vinix-image-ARCH.json`, and `SHA256SUMS` from the
same release. Download the `vinix-packages-ARCH.json` receipt too when the
release includes one. Compare the SHA-256 of each downloaded file with the
corresponding entry in `SHA256SUMS`. These checks rely on obtaining the
checksum list from a trusted release location.

The image manifest records the ISO and compressed boot archive SHA-256,
the Vinix source commit and license file digest, the kernel dependency pin
file digest, the available ui2 revision and license file digest, and the V
compiler version and executable digest. It also inventories the boot
archive's entries with file digests, permissions, ownership and link targets,
and lists the license notices present under `/usr/share/licenses`. The source
commit identifies the exact license and kernel dependency pins to retrieve.
[Vinix license](../LICENSE) · [Kernel dependency pins](../kernel/get-deps)

A ui2 worktree with local changes is flagged in the record. Signed Vinix repository selections
have a separate release package receipt with the publisher keys, indexes,
and the reviewed application deployment. The manifest links that receipt to
the ISO by digest.

To regenerate and compare the inventory, build the host tool from the
checkout. Set the binary path to a suitable directory for your host.

```sh
vinix_repo="$PWD"
v -cc cc -path "@vlib|@vmodules|$vinix_repo|$vinix_repo/build-support|$vinix_repo/tools/accounts" \
    -o /tmp/vinix-image-manifest build-support/isoboot/imagemanifest/main.v
/tmp/vinix-image-manifest verify vinix-amd64.iso vinix-image-amd64.json
```

Append `vinix-packages-amd64.json` to the verification command when the
manifest includes a package receipt. The entry list has a documented order
by path and records the same bytes from the same image and receipt on repeat
runs. The archive digest also covers the original order and metadata.
Use `package-receipt verify-receipt ISO RECEIPT` to recheck the signed selection.
[Release package receipts](../tools/packages/SDK.md#release-image-configuration)

The inventory describes the boot archive and hashes the entire ISO,
including the installer. A rebuilt network tools layer embeds the exact APK
selections at `/usr/share/vinix/provenance/alpine-network.json`. Its receipt
records the APK archive SHA-256, package version, architecture, declared license,
and Alpine recipe name and commit when available. The image manifest's
`alpine_network` field binds that receipt and lists the regular files whose
paths and SHA-256 match each APK in the finished ISO. Removed files, aliases
and files replaced by later overlays are outside that list. The release
image's package-manager database can remain empty.
[Alpine package metadata](https://github.com/alpinelinux/apk-tools/blob/master/doc/apk-package.5.scd)

Rebuilt Alpine userland layers also carry toolchain and utility APK receipts.
The base minirootfs receipt records the pinned archive, declared package
licenses and which regular files still match the archive in the ISO.
Rebuild the AArch64 userland before preparing an ARM64 release so the cached
base, developer-tools and sysroot inputs include the new receipts. The image
verifier can still read earlier inventories. Alpine signature verification,
coverage of remaining prebuilt layers, and external toolchain and layer pins
remain open.
[Alpine userland provenance](alpine-userland-provenance.md)

### Native desktop source and licenses

Desktop builders can embed a receipt from two matching fixed-input builds.
The image manifest verifies the compositor, four services and diagnostics
boot symlink against the qualified overlay. It includes the archived Vinix
and ui2 source revisions and license digests, the build epoch and toolchain
input digests. [Prepare and verify a native desktop receipt](reproducible-native-desktop.md#bind-a-qualification-to-a-release-image)

### Rebuilt musl loader

The native musl stager installs `/usr/share/vinix/provenance/musl.json` with
the rebuilt loader. It records the pinned upstream source archive and
copyright notice, the Alpine recipe version, the ordered patch names and
digests, the allocation retention setting and the optional linker page
size. The image manifest's `musl` field includes the receipt and its digest.
The verifier checks the architecture, the full loader and notice digests,
and the `libc.musl-ARCH.so.1` symlink target in the boot archive. Earlier
inventories without this field still verify.
[Native musl build](../build-support/musl/README.md)

### Limine bootloader source and licenses

Both ISO builders ship Limine's BSD-2-Clause license and its complete
third-party notices in `/boot/limine-license.txt` and
`/boot/limine-third-party.md`. They get both notices from the same
checksum-pinned binary release archive used for the boot components. The ISO
also carries `/boot/limine-provenance.json` with the upstream binary and
source archive URLs and pins, the architecture, the EFI loader origin, and
the measured boot files and notices.

The image manifest's optional `limine` entry binds that receipt and lists
full SHA-256 digests of the measured files as stored in the ISO. Its verifier
reads those files back and checks the receipt. The AMD64 BIOS CD comparison
zeros bytes 8 through 63 in the receipt digest, where xorriso writes the
El Torito boot information table. The manifest also records the final digest
over all bytes. The AArch64 receipt hashes the patched optical CD image and
the standalone EFI file separately.

On AMD64 the builder compares the staged input files to the pinned upstream
binary archive even when its extracted cache is already present. On AArch64
it checks the original optical template against that archive. For a normal
Vinix AArch64 loader build the receipt identifies the compatibility patch
by digest and names the expected upstream sources. With
`VINIX_AARCH64_ISO_EFI` it records the supplied loader's bytes as
`external-loader`. The source build can use a cached source tree. The
receipt records the source pin and patch, while the exact loader digest
identifies the built binary. Boot sectors and installer partitions remain
covered by the whole-ISO checksum. Earlier inventories without the Limine
entry still verify.

Set `TMPDIR` to an existing writable directory to place the temporary
Limine archive extraction workspace on a separate filesystem. Both
builders use a private subdirectory and remove it after provenance
staging. A nonempty, unusable `TMPDIR` fails with the selected path in the
error.

### Reassemble the same inputs

The AMD64 and AArch64 assembly scripts honor `SOURCE_DATE_EPOCH` to reproduce
ISO bytes from identical input files and tool versions. Independent production
rebuilds still require reproducible kernel, userland, bootloader and installer
inputs. [Reproducible ISO assembly](reproducible-iso-assembly.md)

## Verify a signed release

Obtain the release signing public key through a trusted channel and check
its fingerprint there. Put that key in an OpenSSH allowed-signers file under
the expected release repository principal. For an Ed25519 key the entry has
this form.

```text
vlang/vinix namespaces="release@vinix-os.org" ssh-ed25519 <trusted-public-key-data>
```

Download `SHA256SUMS` and `SHA256SUMS.sig` with the release assets. Build
the verifier from a trusted Vinix checkout. In the verification command,
use the expected release tag and full source commit ID. The signature
authenticates those values, the repository name and the release asset
checksums. The final checksum entry covers the detached signature itself.

```sh
vinix_repo="$PWD"
v -cc cc -path "@vlib|@vmodules|$vinix_repo|$vinix_repo/tools/accounts" \
    -o /tmp/vinix-release-signature build-support/isoboot/releasesignature/main.v

cd /path/to/downloads
/tmp/vinix-release-signature verify vlang/vinix "$expected_tag" "$expected_commit" \
    SHA256SUMS SHA256SUMS.sig /path/to/trusted-release-signers \
    vinix-amd64.iso vinix-image-amd64.json
```

List each downloaded asset after the allowed-signers file, including the
package receipt when present. Each asset reports `OK` when its bytes match
the authenticated checksum.
Production release signing still requires the project to provision a key
and distribute its trusted public key.

## Maintain an installed system

Check your exact platform, boot mode and storage requirements before installing.
[Hardware qualification matrix](hardware-qualification.md) · [Disk installation guide](../README.md#install-vinix-on-a-disk)

Run `vinix-admin updates status-json` locally or over SSH to read the
installed release and the cached release notice. Version 1 reports
`installed` and `cached_latest` as objects with `tag` and `channel`. Each
is `null` when the file is missing, unreadable or lacks a valid stable or
preview release tag. The boot cache stays readable after the desktop shows
its update notice. A private marker tied to the kernel boot ID suppresses
the notice when the same account reloads the desktop during that boot.

`comparison` reports `cached_newer`, `same_release` or `installed_newer`
for two releases in the same channel. It reports `different_channel` for
stable and preview tags, or `unknown` when either tag is unavailable. The
comparison uses the calendar date and the numeric same-day release number.

Review a downloaded signed release against the target architecture and installed
tag before preparing installation media. [Signed system image review](system-update-review.md)

Save a restorable backup of personal data and keep the old ISO before replacing
an installed system.
Prepared UEFI ext2 installations can keep the current system and install the
verified candidate into a separate boot and root partition pair. Select either
pair in firmware. [Alternate system installation](iso-partition-install.md#install-a-candidate-alongside-the-current-system)

Test the new image on the intended machine in a live session or on a spare
disk. The erase-and-install option replaces every partition and file on the
selected disk. Use the documented legacy-disk entry only for disks created
by the legacy installer. Recover a previous release using the corresponding
boot media and your backup.

Maintenance targets the newest stable release. Report regressions with the release
tag, architecture, hardware model, and the shortest workflow that shows the
problem. The security maintenance policy records acknowledgement, disclosure
and remediation targets.
[Report a security issue](../SECURITY.md) · [Security maintenance policy](security-process.md)

## Verification

The amd64 and arm64 ISOs from `iso-2026-11-28`, source revision
`c34a6707e1d8d3a23d0b1bfe6e6dbb16290e4f75`, reproduced their generated
inventories byte for byte. The verifier read 3,251 amd64 and 3,052 arm64
entries and refused a mismatched image or package receipt.

A local GitHub fixture passed five release handoffs and refusals, including
preview publication with migration notes, hosted signed-package receipts,
and a receipt changed during boot testing. The signed-package fixture
passed 35 receipt controls per architecture. The images, fixtures and logs are
in `~/.local/state/vinix/section18-release.EmqRUY/`. Its `SHA256SUMS` has digest
`cedf5da0fa9518be0045d32e37957c865e063532f9b38c9c60fb17be0f3c51ce`.

### Alpine network layer

The network builders staged 37 APKs on each architecture. The ISO inventory
tool reproduced byte-identical manifests for both network-layer fixtures and
matched 368 regular files per fixture, including OpenSSH's PAM server, Git
and curl. It rejected an architecture mismatch and reverified both earlier
production images against their original manifests. The fixtures exercise
staging and inventory verification without booting a desktop.

The fixture image records use source revision `2d8498bed484a49c0c51db36a5b56cbceb31c758`.
The build logs, selected archives and ISO fixtures are in
`~/.local/state/vinix/section18-alpine-provenance`. The verified workspace
inventory beside it has SHA-256
`c7147ba7c9c935ec4660a156f34c2cf3394d3fc9c3207b094f5417ede84a5fe7`.

The local release handoff fixture also passed all five focused cases with the
provenance reader in place. Logs and the fixture driver are in
`~/.local/state/vinix/section18-alpine-publication`. The verified workspace
inventory has SHA-256
`1dd82ed00071a0dc7c88148e73f7b3884f72508fd542f77538bb250f6c3285ba`.

### Limine provenance qualification

The production assembly paths with the scoped changes in `6f3d52a9e` each
produced two byte-identical ISOs using the pinned Limine 12.9.3 binary
archive and synthetic kernel and initramfs payloads. The AArch64 pair
used the externally supplied compatibility loader. Both regenerated
their new inventories byte for byte, verified the exact optical files,
and rejected an altered license notice against the unchanged receipt.
To repeat these controls, pass the compiled `vinix-image-manifest` as the
last argument to the [fixed-input assembly fixture](reproducible-iso-assembly.md#verification).

A separate AArch64 assembly built the actual EFI loader in a private copy
of the retained patched source tree. Its inventory reported the Vinix
source-build origin and matched the compatibility patch SHA-256. Native V
receipt tests, the AArch64 patch fixture and the signed prepared-release
handoff all passed. Both retained November 28 production ISOs also
verified against their original inventories, with 3,251 amd64 and 3,052
arm64 initramfs entries.

The scoped patch, real bootloader inputs, generated ISO fixtures,
inventories and test logs are in
`~/.local/state/vinix/section18-limine-provenance.uhpl9R/limine-provenance.tar.zst`.
Its SHA-256 is
`9410a802121147d68d02f5cad0e3355eb7a001e7f08f46fba491fc09ecde00c3`.
The decoded archive matched the original paths, bytes, types, modes and
link targets.

### Limine scratch qualification

Revision `c122c9073` passed three native receipt cases. They verified the
selected scratch directory and its private mode, rejection of unusable
paths, and cleanup after both success and a changed loader. The host ISO
scripts assembled retained AArch64 and x86-64 kernels and initramfs files
with space-bearing `TMPDIR` paths. The checks extracted the final receipts
and verified all four AArch64 and six x86-64 Limine files. Both builders
also passed the fixed-input reproducibility fixture.

The shared checkout replayed the x86-64 diagnostics guest with the stock
helper and a space-bearing `TMPDIR`. The source patch, input and ISO hashes,
extracted files and logs are in
`~/.local/state/vinix/section18-limine-provenance-scratch.eEA0ct`.
The verified sibling `.inventory.json` has SHA-256
`a96feaeceefac74cefcf38ec69c1719d858555a4ce9d59cfbbca2b9f53101259`.

### Rebuilt musl loader qualification

The native stager rebuilt musl 1.2.5 on AArch64 and x86-64 from the pinned
upstream source with loaders from the retained Alpine 3.21.7 minirootfs
images. An additional AArch64 build used musl 1.2.6 and the original loader
from the Alpine `musl-1.2.6-r3` APK. A second publication of each build
produced the same receipt. The native staging and image manifest tests
passed, including the refusal of a changed cached copyright notice.

Small unbooted ISO fixtures made from each staged loader regenerated their
image manifests byte for byte. They refused a change to the loader, copyright
notice, or runtime symlink with the original receipt still present. Each
fixture also verified a legacy inventory, and the verifier accepted the
older retained Alpine minirootfs inventories for both architectures.

The fixture driver accepts the image manifest tool, architecture, staged root,
new output directory and source commit. The scoped revision was
`6828fade183194e3837f53287ce2eeb42b531eeb`.
[Fixture driver](../tests/iso-musl-provenance/main.v)

The input archives, staged files, ISO fixtures, manifests and logs are in
`~/.local/state/vinix/section18-musl-provenance.REBsqX/`. The verified workspace
inventory beside it has SHA-256
`3326e4646b5db3c7cc0cf0e8e862483aa1eee90750fd53734722b2b21fbd91b1`.

### Release status qualification

Revision `418d68de8` passed all three native administrative routing, release
tag and JSON test files and the three signed system update test files.
The `update-status` guest scenario checked exact JSON and existing text
output, numeric same-day ordering, channel separation and the treatment of
missing, invalid, oversized and private files as unavailable to the caller.

AArch64 HVF and x86-64 TCG both passed the scenario with freshly linked
account tools and again with the exact production-staged executables. The
staging receipts bind the shared release parser by SHA-256. Commit
`177691f9e` replaced deprecated count types that stopped the production
stager at compilation. The native staging failure tests passed.

The source patches, compiler and kernel pins, generated executables,
staging receipts and logs are in
`~/.local/state/vinix/section18-release-status.RM850D`. The verified
sibling `.inventory.json` has SHA-256
`0743cf56f76039a93aab66a24283cdeb707c177157abcf9d7b7539ccf6c4e3a3`.

### Retained boot release cache qualification

Revision `768e3f4f7` passed the headless compositor's `version_check` suite
and three native marker and session runtime test files. The compositor
checks kept the cache byte-for-byte after the notice opened and after
reload suppressed it. The marker tests checked reuse on the same boot,
renewal for a new boot and refusal of unsafe files and links.

AArch64 HVF and x86-64 TCG passed the `update-status` scenario with the
production-staged account tools. Each guest used the compositor's marker code
under two ordinary accounts. It checked the second claim in the same boot,
account isolation and identical `vinix-admin updates status-json` output
after claiming the notice.

The source patch, guest workspaces, commands and logs are in
`~/.local/state/vinix/section18-release-cache.eXzqu8`. The verified sibling
`.inventory.json` has SHA-256
`4eec7b488fee18fd68fcc7bdef188a57239fbdb4200ad04588eecaf81a0c9425`.
