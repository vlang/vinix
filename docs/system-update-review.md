# Review, stage, select and check a signed system image candidate

`vinix-system-update` reviews a local release directory on a workstation and
can stage the approved assets for maintenance.
Record the target architecture and installed release from the target machine.
`vinix-admin updates status` displays its installed release tag. Obtain the
expected release tag, full source commit ID, and trusted OpenSSH allowed
signers through the release workflow. [Signed release verification](release-management.md#verify-a-signed-release)

Build the tool from a trusted checkout with V. The verifier invokes the
workstation's `ssh-keygen`.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts' \
    -o /tmp/vinix-system-update tools/system-update
```

Keep `SHA256SUMS`, `SHA256SUMS.sig`, and the ISO and image inventory for the
target architecture in one directory. Include the package receipt when the
image inventory references one. Pass `x86_64` or `aarch64` as the target
architecture even when the review workstation has a different architecture.

```sh
/tmp/vinix-system-update review "$release_directory" "$allowed_signers" \
    x86_64 "$installed_tag" "$expected_tag" "$expected_commit"
```

The command authenticates the release checksum list as `vlang/vinix`, compares
the declared installation marker, architecture, and commit with the selected
release, and hashes all bytes of the selected ISO. A referenced package
receipt must match its authenticated digest and identify the same ISO and
architecture. Dated stable and preview releases must advance within the
target's existing channel. For releases on the same day, `-2`, `-3`, and
later suffixes are compared numerically.

The JSON review includes both tags, the release commit, the chosen asset
lengths and hashes, and a fingerprint that binds the review to the trust
file and release checksums. To confirm the review again with current target
information, pass the approved fingerprint followed by the same arguments.

```sh
/tmp/vinix-system-update check "$approved_fingerprint" \
    "$release_directory" "$allowed_signers" \
    x86_64 "$installed_tag" "$expected_tag" "$expected_commit"
```

## Stage an approved candidate

Choose a new cache directory inside an existing directory owned by the
invoking user and protected from other writers. Use a local filesystem on a
macOS or Linux workstation that supports exclusive atomic directory rename
and directory flushes. Allow free space for the complete selected ISO and its
metadata.

```sh
/tmp/vinix-system-update stage "$approved_fingerprint" \
    "$release_directory" "$allowed_signers" \
    x86_64 "$installed_tag" "$expected_tag" "$expected_commit" "$new_cache_dir"
```

The command stages the selected ISO and image inventory, its package receipt
when present, and the original checksum list and signature. It verifies the
copied bytes with the supplied signer file, confirms the approved fingerprint,
and publishes the complete cache in one rename. The cache directory has mode
`0700`, and its files have mode `0600`. Keep the allowed-signers file in its
trusted location for later checks.

An existing destination is refused. If a copy or validation fails, or SIGINT
or SIGTERM interrupts preparation, the command removes the unpublished stage.
After an abrupt termination, a private `.vinix-update-*` sibling can be left
behind. Remove it once the associated staging process has exited. If a
post-publication flush fails, inspect and recheck the destination before
retrying.

Before using the cache, rerun `check` with the current installed release tag and
the trusted signers.

```sh
/tmp/vinix-system-update check "$approved_fingerprint" \
    "$new_cache_dir" "$allowed_signers" \
    x86_64 "$installed_tag" "$expected_tag" "$expected_commit"
```

Use the verified cache to prepare installation media. A prepared UEFI ext2
installation can keep the current kernel and root while you install the
candidate into an alternate partition pair. Select either system in firmware.
[Alternate system installation](iso-partition-install.md#install-a-candidate-alongside-the-current-system)

See the installed system maintenance guidance for backups and other layouts.
[Installed system maintenance](release-management.md#maintain-an-installed-system)

## Select and restore separate trial media

Keep a trial media directory of mode `0700` owned by the workstation user.
Use one directory per target architecture. Stage each approved image under
the name `generation-FINGERPRINT` inside that directory.

```sh
mkdir -m 700 "$media_dir"
/tmp/vinix-system-update stage "$approved_fingerprint" \
    "$release_directory" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit" \
    "$media_dir/generation-$approved_fingerprint"
```

Select the staged generation with its original review arguments.

```sh
/tmp/vinix-system-update select-media "$approved_fingerprint" \
    "$media_dir" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit"
```

The command verifies the staged signature, assets and review fingerprint
before replacing the relative `boot.iso` link in one rename and flushing
its directory. It preserves both the selected image and the earlier caches.
Cancellation before publication preserves the previous selection. The JSON
includes the stable path, selected target and previous target so the operator
can record which image was selected. After an abrupt interruption, a private
`.vinix-media-*` sibling may remain and can be removed after the process exits.
If the final directory flush fails, inspect the selector and reselect an
approved generation.

Attach `boot.iso` as read-only optical media to a fresh virtual machine with
firmware for the target architecture. Expose only the trial media and choose
**Try Vinix** for the live boot. Preserve the previous generation and its
review arguments. To restore it for the next boot, repeat `select-media`
with that generation's approved fingerprint, original review base, tag and
commit. Each selection checks the retained bytes again. Keep the staged
generations intact while using their media. This workflow switches separate
boot media.

## Verify the live trial boot

Generate a fresh challenge on the workstation after selecting a generation.
Keep it with that selection and use a new one for each boot, including a
restored generation.

```sh
challenge=$(/tmp/vinix-system-update boot-challenge)
```

After **Try Vinix** starts, pass the challenge to the guest's administrative
CLI. The command runs as the caller and needs only read access to the live
root. Copy its single JSON line back to the workstation as `receipt.json`.

```sh
vinix-admin updates trial-receipt "$challenge"
```

On the workstation, use the original selection arguments and your locally
recorded challenge. Keep the approved generation selected throughout the
boot and check.

```sh
/tmp/vinix-system-update check-boot "$approved_fingerprint" \
    "$media_dir" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit" \
    "$challenge" receipt.json
```

The check verifies the current `boot.iso` target, full ISO bytes and release
signature again. It requires the guest to report a Vinix RAM root, the expected
release and machine architecture, and the challenge. It compares the guest's
SHA-256 measurements of `/.vinix-image-id`, `/etc/vinix-release` and `/sbin/init`
with the corresponding regular files in the signed image inventory. The
command prints the verified review and the guest observations as JSON.

The receipt covers the three measured files and depends on trusted access to
the booted guest. A host with a compromised guest or console needs a separate
attestation mechanism. For a previous release without the receipt command, use
a compatible `vinix-admin` built from a trusted checkout and run it inside the
guest, leaving the measured files intact.

## Verify an installed UEFI slot

Review and stage the candidate as above. Recheck the approved cache before
preparing the installer, then use its exact ISO bytes to install the alternate
slot. Before rebooting, record the GPT UUID of the **Vinix Boot B** EFI
partition. Detach the installer and select that EFI partition in firmware.
[Alternate system installation](iso-partition-install.md#install-a-candidate-alongside-the-current-system)

Generate a fresh `boot-challenge` on the workstation and give it to the
running system. Copy the resulting JSON line to `installed.json` through a
trusted connection to that system. The command uses the caller's read access.

```sh
vinix-admin updates installed-receipt "$challenge"
```

Check the report using the original review base tag, selected staged cache,
and the recorded EFI partition UUID.

```sh
/tmp/vinix-system-update check-installed "$approved_fingerprint" \
    "$new_cache_dir" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit" \
    "$challenge" "$esp_partuuid" installed.json
```

The verifier authenticates the cache and complete ISO again. It checks the
challenge, release, architecture, ext2 root and EFI UUID, then compares the
release marker, source image marker and init executable with the signed
inventory. The guest reads the GPT disk, EFI partition and system partition
UUIDs that the kernel publishes after checking the disk boot. The installer keeps
the original ISO marker in `/.vinix-source-image-id` for this comparison.
The receipt depends on trusted access to the running guest. It covers these
three files and the reported slot identity.

This command requires a disk boot of a prepared ext2 slot with the retained
source marker. When rolling back to a slot installed with this feature, use
a new challenge, the older release's reviewed cache and that slot's EFI UUID.
Firmware can also boot an older installation created before receipt support.

### Verify desktop first-frame readiness

Before restarting into the candidate, read the current kernel UUID through
your trusted management connection and save it on the workstation.

```sh
cat /proc/sys/kernel/random/boot_id
```

Create a fresh challenge for the candidate boot. On the new installed
system, run the readiness command with root credentials. Transfer its
single JSON line as `ready.json` through the trusted connection.

```sh
vinix-admin updates installed-ready "$challenge"
```

The command succeeds when the root-private journal contains the boot
helper's desktop first-frame event for the current kernel UUID. It includes
the normal installed measurements and GPT slot identity. It keeps other
journal contents private. If the probe has not recorded the first frame,
the command exits with an error and prints no receipt. An earlier boot's
event cannot satisfy the probe.

```sh
/tmp/vinix-system-update check-installed-ready "$approved_fingerprint" \
    "$new_cache_dir" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit" \
    "$challenge" "$esp_partuuid" "$previous_boot_id" ready.json
```

The verifier uses the signed cache and the installed-slot checks described
above, then requires the expected first-frame condition and a kernel UUID
different from the saved one. The condition represents the boot helper's
console graphics observation. Receipt verification relies on trusted guest
access.

### Verify live health on the installed slot

After obtaining `ready.json`, generate a separate challenge on the
workstation with `vinix-system-update boot-challenge`. Send this challenge
to the account that owns the candidate's running desktop, then collect the
command's standard output as `health.json` over the trusted connection.

```sh
vinix-admin diagnostics desktop-health-receipt "$health_challenge"
```

```sh
/tmp/vinix-system-update check-installed-health "$approved_fingerprint" \
    "$new_cache_dir" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit" \
    "$challenge" "$esp_partuuid" "$previous_boot_id" ready.json \
    "$health_challenge" health.json
```

The verifier checks the signed installed inventory, the expected slot and
first-frame receipt, the separate health challenge, and a `responsive`
result for the same boot UUID. The receipt reports one observation.
Generate a new challenge for each sample and authenticate the connection
used to collect both receipts. Operators control resets and permanent
slot promotion. The offline OVMF tool can stage a reviewed persistent boot
order for a verified x86-64 QEMU slot.
[Desktop health](administration.md) · [Reviewed slot promotion](iso-partition-install.md#promote-a-verified-slot-for-future-x86-64-qemu-boots)

### Observe installed desktop health over SSH

Use the same `ready.json` and review inputs to collect a short health
observation from one named host in a fleet inventory. Set its SSH account
to the ordinary user who owns the running desktop. The workstation needs
non-interactive SSH credentials for that account.
[Fleet inventory format](fleet-deployment.md)

```sh
/tmp/vinix-system-update observe-installed-health "$approved_fingerprint" \
    "$new_cache_dir" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit" \
    "$challenge" "$esp_partuuid" "$previous_boot_id" ready.json \
    fleet.tsv desktop-host
```

The command verifies the signed cache and first-frame receipt before opening
an SSH connection. It authenticates the selected host with its inventory
key and sends a fresh challenge for each of three requests. Each request
has a ten-second timeout and starts at least three seconds after the
previous reply.

On success, one JSON result includes the pinned endpoint, verified
installed receipt, and all three responsive receipts with monotonic
request and reply times in milliseconds since sampling began. A
nonresponsive state, different boot UUID, bad challenge, or SSH failure
ends the observation with an error. Use the result when deciding whether
to keep or roll back the candidate. An x86-64 QEMU workstation can stage
an approved promotion or select it for the next launch in the same
invocation that collects these samples.
[SSH observation qualification](../tests/installed-health-ssh/README.md), [health-gated promotion](iso-partition-install.md#stage-a-promotion-after-checking-live-health), [verified template selection](iso-partition-install.md#verify-health-and-select-the-next-template)

#### Collect readiness and health together

For a running installed slot with `vinix-diagnostics installed-ready`, use
one read-only observation to retrieve both kinds of evidence over pinned SSH.
Supply the expected EFI partition UUID, the UUID of the previous boot, and
a fresh boot challenge.

```sh
/tmp/vinix-system-update observe-installed-health-ssh "$approved_fingerprint" \
    "$new_cache_dir" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit" \
    "$challenge" "$esp_partuuid" "$previous_boot_id" fleet.tsv desktop-host 30
```

After verifying the local signed cache and inventory, the workstation waits
up to the specified 1 to 120 seconds for the guest's first-frame receipt.
It retries an unpublished first frame or an SSH connection still starting.
The receipt must match the challenge, signed installed measurement, expected
slot and a different boot UUID from the previous boot. The same pinned
endpoint then answers the three health challenges for that verified boot.
The command returns the standard observation JSON.

### Confirm a managed VM trial

Start the one-shot trial with `vinix-vm trial-slot`. When the installed guest
includes `vinix-diagnostics installed-ready`, the workstation can collect
readiness and health over the desktop account's pinned SSH connection.
[Managed QEMU virtual machines](../tools/development/virtual-machines.md)

```sh
/tmp/vinix-system-update confirm-managed-trial-ssh "$approved_fingerprint" \
    "$new_cache_dir" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit" \
    "$vm_state" fleet.tsv desktop-host
```

The workstation checks the signed cache first. It retries a missing first-frame
stamp or an SSH connection still starting, within the trial's remaining time.
The root boot helper publishes the boot UUID when the desktop reaches its first
frame. The SSH command uses this stamp to return a receipt with the active
ticket's challenge. Readiness and all three health samples use the same pinned
endpoint. The result includes the receipt and readiness attempt count.

An operator who collects the receipt through a trusted guest root console can
submit it explicitly. Read the challenge from `$vm_state/slot-trial.json` and
run `vinix-admin updates installed-ready CHALLENGE` in the guest.

```sh
/tmp/vinix-system-update confirm-managed-trial "$approved_fingerprint" \
    "$new_cache_dir" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit" \
    "$vm_state" ready.json fleet.tsv desktop-host
```

The command takes the challenge, candidate EFI partition and previous boot
UUID from the active ticket. It checks the signed image and then collects
three responsive SSH samples from the verified boot. The sample requests
reserve time for the three-second spacing within the controller's deadline.
Confirmation requires that the private state directory and the ticket still
identify the same trial when sampling finishes.

The JSON result includes the ticket and all three observations. Confirmation
keeps the current trial guest running. To make the candidate the default for
future boots, review and select a persistent template separately.
[Verify health and select the next template](iso-partition-install.md#verify-health-and-select-the-next-template)

The native checks for revision `5873a83aa` exercised late and duplicate
confirmation, replacement of the state directory, and a timely marker read
after the deadline. The trial command refused a window too short for three
samples before opening the inputs. The existing loopback OpenSSH fixture
also passed the standalone observer's cadence, replay and trust checks.
The tool, logs and input pins are in
`~/.local/state/vinix/section18-slot-confirmation.d5YIcm`. Its verified sibling
inventory has SHA-256
`0677b2681ee6710c92db45d1ea104115fad69b22e964d9c301956a2536e85471`.

## Qualification

The focused test requires `ssh-keygen` and `xorriso`. It signs disposable ISO
bundles and checks both architectures, same-day ordering, stale fingerprints,
changed assets, omitted receipts, and identity mismatches. It also checks cache
contents and permissions, insufficient disk space, cancellation after copying
starts, a concurrent destination claim, and corruption. The original release
signature suite exercises the shared verifier with the existing CLI.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts' test \
    tools/system-update build-support/isoboot/releasesignature
```

The integration fixture captures and verifies both image inventories with the
release's image manifest tool, signs their common checksum list, and runs
review, check, and stage. It moves the source bundle aside and verifies both
independent caches against their approved fingerprints. Build the image
manifest and signature tools and pass their executable paths to the fixture.
[Release management](release-management.md)

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts|build-support' run \
    tests/system-update-review "$image_manifest" "$release_signature" \
    /tmp/vinix-system-update "$new_fixture_directory"
```

The trial media fixture uses the same release tools and a built Vinix kernel.
It assembles optical images with the production ISO builders, runs select and
restore, and starts each fresh UEFI guest from the same read-only optical
path. Each guest requests its challenge over a private serial socket and
captures the receipt with `vinix-admin`. The workstation verifies the three
boots and rejects reused challenges, a receipt for an unselected image and a
previous generation's image-ID measurement.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts|tests/hardware-platform' run \
    tests/system-update-media /tmp/vinix-system-update "$image_manifest" \
    "$release_signature" "$x86_64_kernel" "$new_media_fixture_directory"
```

The fixture defaults to x86-64. For AArch64, pass the AArch64 kernel and
append `--arch aarch64`. The AArch64 run uses the patched Limine EFI loader
at `boot-image/limine-bin/BOOTAA64.EFI` or at `VINIX_AARCH64_ISO_EFI` when
set. Both runs use the hardware test suite's compiler and emulator options.
[Hardware platform tests](../tests/hardware-platform/README.md)

Revision `98dd8f17a` passed the two review cases and the existing release
signature test. The integration fixture verified signed x86-64 and AArch64
ISO bundles and produced byte-identical reviews before and after fingerprint
approval. The bundles used minimal ISO files and a disposable workstation key.

The complete fixture workspace, binaries and test logs are retained in
`~/.local/state/vinix/section18-system-update.LFrUST`. Its verified adjacent
`.inventory.json` has SHA-256
`c19b84e1071e6e57be49fb57891d705af97af5250520c93a5088395a1ef7ea83`.

Revision `ae72903e6` passed the focused staging and shared signature suites
on macOS with APFS. Using the release tools, the fixture generated and signed
both x86-64 and AArch64 image inventories, staged only the selected assets,
and produced byte-identical checks from each cache after moving the source
bundle. V also generated C for the Linux target.

The fixture workspace, binaries, and logs are retained in
`~/.local/state/vinix/section18-update-stage.bb2tRm/evidence.tar.gz`. The
complete archive was checked against the original workspace. Its SHA-256 is
`643ff3ffd3bfbfd17cd931ed7e20ce9030637cfbffeee7efcdb7f4b0c935f695`.

Revision `1e46a10d6` passed signed trial media selection and restoration with
x86-64 and AArch64 image inputs on macOS. The focused tests checked
cancellation after the temporary link was prepared, rejection of a same-size
ISO mutation before publication, and preservation of the earlier selection and
both retained images. V-generated x86-64 Linux code linked as a static executable.

In the x86-64 UEFI fixture, fresh guests booted the original trial, the newer
trial and the restored original through the same `boot.iso`. Each guest reported
the expected release from its initramfs and powered off. Both retained image
digests matched their signed source assets after restoration. The guests used
read-only optical media and firmware.

The complete fixture workspace was verified against the archive at
`~/.local/state/vinix/section18-trial-media/trial-media.tar.zst`. The archive
has SHA-256 `87a6aee0b1deb4fee01d2fe19ab9f185235a2eb6548c9a1796e790aeba9c6fcd`.

Revision `d28746c95` passed the focused update, administration CLI and signature
suites. The signed review and staging integration passed for x86-64 and
AArch64. The x86-64 Linux workstation tool and AArch64 guest CLI linked
statically.

Three fresh x86-64 UEFI guests booted the original, candidate and restored
original images through the same read-only optical path. Each boot ran
`vinix-admin updates trial-receipt` as UID and GID 1000. The workstation
verified all three receipts and refused stale challenges, a receipt for an
unselected generation, and a stale image-ID hash paired with the correct
candidate challenge. The test also rechecked both retained ISO hashes.

The complete fixture workspace, tool builds and logs were verified against
`~/.local/state/vinix/section18-trial-boot-receipt/trial-boot-receipt.tar.zst`.
The archive has SHA-256
`4597ad3fd378286a3e428df3e0611ffa322779f44a99c3c5bc761f681173d60d`.

### AArch64 optical trial qualification

Fixture revision `5f94d26d2` passed three read-only UEFI optical boots on
AArch64 HVF and reran all three on x86-64 TCG with the existing invocation.
For each architecture, `boot.iso` selected the original, the candidate and
the restored original. Each guest ran `vinix-admin updates trial-receipt`
as UID and GID 1000. The verifier rejected stale challenges, a receipt for
an unselected generation and a stale image-ID digest. Both staged and source
ISO bundles matched their signed checksums after the restore. The three
focused update and release signature test files also passed.

The complete fixture workspaces, input binaries and digests, source patch
and logs were verified against the archive at
`~/.local/state/vinix/section18-arm-trial-optical/signed-optical-trials.tar.zst`.
The compressed archive has SHA-256
`15b0653527503444168605095d59469d72ac91ff005e6e4827d65de8a662beac`.
