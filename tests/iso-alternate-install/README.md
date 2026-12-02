# Alternate system installation and rollback

The runner assembles two Vinix installer ISOs around different kernels with
the standard x86-64 image builder. It replays the generated installation
entry as the sole entry in each fixture ISO for unattended boots. Its
disposable GPT disk has an unrelated partition and two prepared EFI and ext2
pairs. The fixture installs the original root, refuses writing to an occupied
candidate root, and interrupts the candidate installer after the pending
marker and a partial EFI write. It boots the original root before retrying
the candidate installer.

After removing the optical media, QEMU boots each root from the
corresponding EFI partition on the same disk. Each guest reads its release and
demonstrates that its own persistent file survived. A byte comparison by digest
covers both original volumes across candidate installation and boot. Both GPT
copies and the neighboring partition are also compared across the whole test.

Provide original and candidate x86-64 kernel ELFs, QEMU's blank OVMF variable
template and a new workspace directory. The original kernel may predate the
alternate-slot feature. The fixture requires QEMU, `sgdisk`, `xorriso`, and the
standard Vinix AMD64 cross and ISO build tools.

```sh
v -cc cc -path '@vlib|@vmodules|.|tests/hardware-platform' run \
    tests/iso-alternate-install /path/to/original/kernel /path/to/candidate/kernel \
    /path/to/qemu/edk2-i386-vars.fd /path/to/new-workspace
```

An EFI boot option in a private OVMF variable image names the actual GPT
partition GUID and its `EFI/BOOT/BOOTX64.EFI`. The runner uses an EDK II
authenticated-format variable store with regular boot variables.
[EDK II variable record format](https://github.com/tianocore/edk2/blob/master/MdeModulePkg/Include/Guid/VariableFormat.h)

### Signed media and installed receipts

Append `--signed SYSTEM_UPDATE IMAGE_MANIFEST RELEASE_SIGNATURE` with absolute
paths to the three release tools to run the seven boots through the signed
workflow. Both kernels must expose a boot UUID and keep the signed ISO
marker in a prepared ext2 installation. The fixture signs the exact
unattended optical images, reviews and stages them, and attaches the staged
bytes directly.
The disk-only guests run `vinix-admin updates installed-receipt` under
UID and GID 1000 with a fresh challenge from the workstation. The verifier
checks both installed slots, refuses a wrong EFI UUID, stale challenge and
stale source marker, and compares both installed EFI kernel files with the
corresponding signed ISO. Provisioning boots must refuse an installed receipt.
The same disk-only boots exercise the production first-frame helper using
a console graphics transition. The readiness command refuses UID 1000 and
requires evidence for the current boot. The final restored-original boot
checks that the earlier journal event on that root cannot establish
readiness before the probe runs again. The workstation checks the candidate
and original readiness receipts against their approved signed images.
The disposable signing key stays in temporary
storage. The `VINIX_SIGNED_SLOT_SOURCE` override identifies the source Git
repository when the runner is built from an isolated source snapshot.
[Signed system image tools](../../docs/system-update-review.md)

### One-shot boot

Run the one-shot fixture against the retained signed QEMU evidence containing
`target.qcow2`, `boot-alternate.receipt.json`, and `rollback-original.receipt.json`.
Build the boot selection and signed system update workstation tools first.
The fixture keeps the signed disk as a read-only backing file and uses one
writable overlay. It provisions both known ESP paths in a private VARS file.

```sh
v -cc cc -o /tmp/vinix-uefi-boot-once tools/uefi-boot-once
v -cc cc -path '@vlib|@vmodules|.|tests/hardware-platform' run \
    tests/iso-alternate-install --boot-once /tmp/vinix-uefi-boot-once \
    "$system_update" "$signed_qemu_evidence" "$ovmf_vars" "$new_state_dir"
```

The fixture boots the original before review. It refuses a stale fingerprint
and an attempt to overwrite the original file, then stages the trial VARS
copy. A second review of the copy refuses the pending `BootNext`. The
candidate boots once and the original returns using that same copy. Fresh
installed receipts must match the previously verified signed releases and
slot identities, and both guests must find their independent persistent
markers. `BootOrder` remains identical and the input disk and reviewed VARS
file retain their original SHA-256 digests. [One-boot procedure](../../docs/iso-partition-install.md#try-the-candidate-for-one-boot-in-x86-64-qemu)

### Supervised installed-slot trial

Use the original signed fixture workspace, whose `qemu` directory contains
both approved image caches, approval receipts, trusted signers, and the
prepared `target.qcow2`. Verify the workspace against the published signed
installed-slot archive checksum below before running. Keep its inputs
unchanged during the trial.

```sh
v -cc cc -path '@vlib|@vmodules|.|tests/hardware-platform' run \
    tests/iso-alternate-install --boot-health /tmp/vinix-uefi-boot-once \
    "$system_update" "$signed_qemu_evidence" "$ovmf_vars" "$new_state_dir" 100
```

The command uses a fresh overlay and private VARS copy for each run. It
requires the expected persistent-file marker and a fresh installed receipt for
the candidate before the deadline. The existing verifier checks the signed
image, the EFI partition UUID and the challenge. The candidate result also
matches the established disk and root identity. A missing or rejected
candidate receipt triggers a QMP reset of the controller's own guest. The
original then has up to four minutes to return its own verified persistent
marker and receipt. The controller records `candidate-verified` or
`original-restored` in `health-result.json` after checking that `BootNext`
is consumed, `BootOrder` is unchanged, and the source disk and VARS digests
still match.

Repeat the command in a new state directory with
`--withhold-candidate-probe` after the deadline argument to test recovery.
Use a deadline long enough for OVMF and the candidate to reach the receipt
prompt. The controller records the prompt, lets the guest wait for its
challenge, and checks that the actual deadline triggered the reset. The
original must answer a different challenge on the same QEMU process, VARS copy
and overlay. The serial and QMP logs record the boundary between boots.

The supervised mode depends on the signed test guest's private serial probe.
An inaccessible QEMU monitor or a failed original-slot check leaves the run
failed for inspection.

### Supervised desktop first-frame trial

Use the retained [first-frame fixture](#desktop-first-frame-receipt-qualification)
for this mode. Pass its `proof/qemu` directory after verifying the original
workspace against its inventory. The supervisor attaches the retained sparse
`target.raw` as backing for a fresh QCOW2 overlay.

```sh
v -cc cc -path '@vlib|@vmodules|.|tests/hardware-platform' run \
    tests/iso-alternate-install --boot-health-ready /tmp/vinix-uefi-boot-once \
    "$system_update" "$signed_readiness_evidence" "$ovmf_vars" "$new_state_dir" 100
```

The supervisor first verifies fresh original-slot readiness and records its
kernel boot UUID. To confirm the candidate, it verifies the installed receipt
and the matching first-frame receipt against the signed inventory, expected
EFI partition UUID, fresh challenge and baseline boot UUID. If the candidate
cannot provide this evidence by the deadline, the supervisor resets the same
guest and verifies a fresh first-frame receipt from the restored original.

Append `--withhold-candidate-ready` in a new state directory to exercise
recovery after the candidate's installed receipt already passed verification.
This control discards the candidate's first-frame message in the workstation
supervisor. The serial trace still records it. The deadline must trigger the
reset, and the original must answer a new challenge with a fresh boot UUID.
The fixture drives the console transition observed by the production boot
helper, which keeps this check scoped to first-frame evidence in QEMU.

### Supervised live desktop trial

Build a new signed fixture with the session helper installed in each slot.
Use the same host tools and kernels as the signed installed-slot test.

```sh
v -cc cc -path '@vlib|@vmodules|.|tests/hardware-platform' \
    -o /tmp/vinix-slot-test tests/iso-alternate-install
/tmp/vinix-slot-test "$original_kernel" "$candidate_kernel" "$ovmf_vars" \
    "$live_signed_evidence" --signed-live "$system_update" "$image_manifest" "$release_signature"
/tmp/vinix-slot-test --boot-health-live /tmp/vinix-uefi-boot-once \
    "$system_update" "$live_signed_evidence" "$ovmf_vars" "$new_state_dir" 70
```

After verifying both the signed installed receipt and the first-frame receipt,
the supervisor requests three live desktop samples at least three seconds apart.
Each reply carries a fresh challenge and the boot UUID from the verified
first-frame receipt. A failed sample or deadline triggers a reset, followed by
the same receipt and live sampling checks on the restored original slot. The
output directory retains the observed states, challenges, and monotonic request
and result timestamps in the `*.live.json` files.

The guest runs the production session broker and `vinix-admin diagnostics
desktop-health-receipt` under UID 1000. The workstation verifies the final
successful sample with `vinix-system-update check-installed-health` and
retains the original receipt and verification output. The fixture process
makes the same private `take` calls as the compositor's event loop.
With `--stall-candidate-desktop`,
the observer pauses that process after the first responsive sample. The
broker remains available and reports the elapsed polling deadline. The
supervisor requires an observed stall and verifies recovery on the original
slot using the same QEMU process, firmware copy, and disk overlay.

### Signed installed health over OpenSSH

Build a fresh signed fixture with `--signed-ssh` and the packaged AMD64
network root used by the fleet and [guest SSH fixtures](../installed-health-ssh/vinix-guest/README.md).
The builder includes PAM OpenSSH, the Vinix account helpers and the
session broker in the signed installation. Use a kernel with boot UUID
support, disk-only installed receipts and QEMU Ethernet support.

```sh
/tmp/vinix-slot-test "$original_kernel" "$candidate_kernel" "$ovmf_vars" \
    "$ssh_signed_evidence" --signed-ssh "$system_update" "$image_manifest" \
    "$release_signature" "$amd64_network_root"
/tmp/vinix-slot-test --boot-health-ssh /tmp/vinix-uefi-boot-once \
    "$system_update" "$ssh_signed_evidence" "$ovmf_vars" "$new_state_dir"
```

The controller verifies the original readiness receipt, boots the
candidate once from a writable disk overlay and verifies the candidate's
installed and first-frame receipts over the owned serial connection.
It sends a disposable client public key and pins the guest host key
reported on that same connection. The guest generates its private key
in a temporary filesystem. OpenSSH listens through a fresh QEMU
loopback forward with password authentication and SSH forwarding disabled.

After SSH confirms UID 1000 and the installed boot UUID, the workstation's
`observe-installed-health` collects three spaced receipts from the
production session broker. `select-healthy-promotion` then collects its own
samples and switches a private OVMF template bank to the candidate. The test
compares the bank's selected bytes and prepared working copy to the offline
promotion of the same reviewed source. A fixture process drives the
inherited compositor polls. The controller pauses that process over the
serial connection and requires the SSH observer to reject a stalled receipt.
The established disk and firmware input digests are checked again.
The retained workspace includes the readiness receipts, verification
logs, SSH endpoint and samples, QEMU arguments, and writable overlay.

### Promote a live-verified fixture slot

Use the same signed evidence as the live desktop trial and a build of
`vinix-uefi-boot-once` with the promotion commands.

```sh
/tmp/vinix-slot-test --boot-promote-live /tmp/vinix-uefi-boot-once \
    "$system_update" "$live_signed_evidence" "$ovmf_vars" "$new_state_dir" 85
```

After the live trial passes, the fixture stops QEMU, reviews the consumed
one-shot VARS, and stages a new persistent boot order. It boots the candidate
twice from that order, applies a reviewed reversal to another new file, and
boots the original both from the reversal and from a retained original copy.
Each cold boot must supply a fresh signed-inventory measurement and boot UUID.
The fixture keeps the firmware review and `promotion-result.json` with the
boot transcripts. With `--stall-candidate-desktop`, it follows the supervised
fallback path and leaves the existing boot order in effect.

## Qualification

On December 2, 2026, the x86-64 QEMU TCG fixture passed all seven boots
with feature revision `659d2b48d` applied to the frozen `71ecfec47`
source. The original slot used the earlier kernel from `c69c7fb04`. The
runner refused an occupied alternate root and cut power after observing a
pending root marker and the first EFI write. The original booted before and
after retrying the candidate. The disk-only boots selected the individual
EFI partition GUIDs, and both persistent files survived.

The original EFI and 4 GiB root partitions matched byte for byte across
refusal, interruption, and candidate installation and boot. The GPT copies
and unrelated partition also matched. Both native GPT test files passed,
and candidate kernels built for x86-64 and AArch64. Runtime qualification
used x86-64 UEFI.

The complete evidence workspace, including the interrupted sectors, selected
ISOs, kernel builds, source patch, and boot logs, is at
`~/.local/state/vinix/section18-installed-alternate-uefi/alternate-uefi.tar.zst`.
Its SHA-256 is `188ecba6c702dc0c0e9136c0a5f4afa560945bbbb397fc0a96f381ac1d036dee`.
The archived QCOW2 disk matched the whole logical raw disk through
`qemu-img compare`. The decoded archive matched the retained workspace's
bytes, paths, modes, types, and link targets.

### Signed installed-slot qualification

Revision `d60707a9e` passed seven x86-64 UEFI boots on QEMU TCG. The test
installed reviewed and staged ISO bytes, refused an occupied alternate,
cut power after the first EFI write, rebooted the original from disk, and
completed the alternate installation on retry. The workstation verified
fresh receipts from original recovery, the candidate's disk-only boot and
the final rollback. It refused a wrong EFI UUID, an old challenge and a
source marker from the other signed release. Both EFI kernels matched
their signed image bytes. Candidate operations preserved the original EFI
and ext2 partitions, both GPT copies and the neighboring data partition.

Both kernel architectures built. The AArch64 optical original, candidate
and restore regression passed, as did seven native V test files covering
the update, signature, receipt, admin dispatch and partition code. The
x86-64 Linux workstation tool linked statically. The installed-slot
runtime test used x86-64 UEFI.

The complete test workspace is in
`~/.local/state/vinix/section18-signed-installed-slot/signed-installed.tar.zst`
with SHA-256 `375b54df248c9961b2e7c0ae8def08050a84d3c5afece5bd76ac6d6ccf2c86ad`.
The archive includes the frozen source inputs, staged signed images, serial
receipts, firmware settings and both EFI kernel comparisons. The retained
QCOW2 matches the complete logical test disk. The decoded archive matched
the retained paths, bytes, types, modes and link targets.

### One-shot installed-slot qualification

Revision `4e7b51156` passed three disk-only boots in QEMU 11.1.3 with
x86-64 OVMF and TCG. Firmware started `Boot0001`, `Boot0002`, then `Boot0001`.
The last two boots used the same staged pflash copy. OVMF consumed `BootNext`
while preserving `BootOrder` as `[1, 2, 0, 3, 4]`. All three boots returned
fresh receipts matching the signed fixture's release measurements and GPT
slot identities. The original and candidate retained their independent
persistent files. The backing QCOW2 and reviewed VARS file kept their
recorded SHA-256 digests. The fixture also refused a stale fingerprint, the
occupied output name and a review while `BootNext` was pending.

The native V tests passed and an x86-64 Linux build linked statically. The
runtime test used QEMU on macOS. The source, firmware and backing inputs,
serial logs, receipts, and VARS snapshots are preserved in
`~/.local/state/vinix/section18-uefi-boot-once/boot-once.tar.zst`.
The archive SHA-256 is `b5d1f0810a5608d86675bed881b386b6e368394868e69df26124ad94f889f2ae`.
The decoded archive matched the retained paths, bytes, types, modes and
link targets.

### Supervised rollback qualification

Revision `8fbad9e4e` passed healthy and stalled trials on x86-64 QEMU
11.1.3 TCG with OVMF, using the verified signed installed-slot archive.
The healthy candidate returned a fresh receipt that matched its signed
image in 4.761 seconds under a 100-second deadline. It verified the
candidate's durable marker and left the original first in the persistent
boot order.

The second trial withheld the challenge after the candidate reached its
serial receipt prompt. The configured 35-second deadline expired
35.009 seconds after guest start. QMP acknowledged one host reset and
firmware started `Boot0001` after `Boot0002` in the same QEMU process,
on the same VARS copy and overlay. The original verified its durable marker
and returned a new receipt matching the signed original image, challenge,
disk UUID and both partition UUIDs. Firmware consumed `BootNext` and kept
`BootOrder`. The backing image and reviewed VARS digests remained intact.
The manual one-shot regression passed. A substituted candidate approval
failed the preflight verifier before candidate launch, and an invalid
deadline failed before creating state.

The complete inputs, source patch, binary digests, boot workspaces,
verification output and serial and QMP traces are archived at
`~/.local/state/vinix/section18-slot-health/slot-health.tar.zst`.
The verified SHA-256 is
`1485956fb5b64c8ec492b7dddc30be395f56d41199e4c1fa1bf56c4395262431`.
The decoded archive matched its retained original bytes, paths, modes,
types, and link targets.

### Desktop first-frame receipt qualification

Revision `b814108ac`, tested as a scoped patch on `169976c93`, passed the
seven signed installed-slot boots on x86-64 QEMU 11.1.3 TCG with OVMF. The
fixture drove the console graphics transition on the installed root and
ran the production boot helper. The original, candidate and restored
boots produced their installed measurements with distinct kernel UUIDs.
Before the final helper ran, the command rejected the earlier desktop
ready record retained on the original root. Installer boots and UID 1000
could not obtain a readiness receipt.

The workstation verified the candidate and restored original against
their approved signed inventories, expected EFI UUIDs and fresh
challenges. It rejected a receipt reporting the previous boot UUID.
Both boot environments preserved their persistent markers. The five
native test files passed, and the production-mode tool linked statically
for AArch64 and x86-64.

The complete source patch, test binaries, signed cache, logs and sparse raw
disk are retained in
`~/.local/state/vinix/section18-installed-ready.GDzarn/proof`.
The adjacent `installed-ready.inventory.json` passed a full read-back
of logical bytes, paths, sizes, modes, types and link targets. Its SHA-256 is
`ed3510327dd5ca45888fe436f9580879609d8b482594d02e8a0266501a0bc425`.

### Supervised first-frame qualification

Revision `408f11b7d` passed x86-64 QEMU 11.1.3 TCG with OVMF using the
readiness fixture above. The original disk passed a complete inventory check
before both runs. Each run attached that disk through a writable QCOW2
overlay and fetched a fresh original-slot first-frame receipt for its baseline.

The healthy run verified the candidate's installed measurement and first-frame
receipt in 5.426 seconds. In the second run the installed receipt passed and the
supervisor withheld the first-frame message. At 35.029 seconds the deadline
expired and QMP acknowledged one host reset. The original returned a verified
first-frame receipt for a fresh challenge and boot UUID. The reset and
restored receipt checks used the same QEMU process, VARS copy and disk overlay.
Both runs preserved `BootOrder`, consumed `BootNext`, and preserved the source
disk and reviewed VARS hashes.

The earlier one-shot mode and both plain installed-receipt supervisor outcomes
passed again. The readiness mode refused the legacy fault flag and an invalid
deadline before creating state. Five native V test files passed. The guest
fixture drove the production boot helper through the console graphics
transition. Continuous desktop health supervision remains open.

The scoped patch, binary digests, overlays, and all serial and QMP traces
are retained in `~/.local/state/vinix/section18-readiness-supervisor.0jLzT5/proof`.
The adjacent `readiness-supervisor.inventory.json` passed complete read-back
of paths, bytes, sizes, modes, types and targets. Its SHA-256 is
`8510fae65e6ce3cfb276e3263ab313323f6296ec10a4bb40e017a13f7aee2813`.

### Supervised live desktop qualification

Revision `77d05c490` passed with x86-64 QEMU 11.1.3 TCG and OVMF.
The rebuilt signed fixture completed the seven installed-slot boots,
including occupied-slot refusal, an interrupted install and retry, and
verification of both disk-only receipts against signed inventories. The
previous first-frame mode also passed using its retained signed fixture.

The healthy candidate produced three responsive samples across 6.183 seconds
following its verified first-frame receipt. When the observer paused desktop
polling after the first sample, the third sample returned `stalled` and QMP
acknowledged one host reset. The restored original produced a fresh verified
installed receipt and three responsive samples with a different boot UUID. The
runs preserved `BootOrder`, the input VARS, and the backing raw disk. The fixture
used the production broker and status command with a controlled event-loop
caller. Native tests rejected a replayed challenge, a wrong boot UUID and
a duplicate response.

The signed media, sparse disk, overlays, tested binaries, source patch,
sample and QMP traces are retained in
`~/.local/state/vinix/section18-live-slot.65ZGOt/proof`. The QCOW2 headers
retain their original backing path under `/tmp/v18live.T6HTZS`, which links
to the retained proof. The backing-chain checks are in the proof directory.
The verified adjacent `live-slot.inventory.json` has SHA-256
`d54a45d6c2a8730e169f45e82231e098528c41c05ec7df627ef59d87f7026bdc`.

### OVMF slot promotion qualification

The firmware tool at `94560c05f` and fixture at `a1e06fe65` passed on x86-64
QEMU 11.1.3 TCG with OVMF. The fixture reused the verified signed live desktop
inputs above with separate writable overlays for the healthy and stalled
runs. The healthy trial passed the signed installed and first-frame checks
and three live probes before creating the promotion review.

The review changed `[1, 2, 0, 3, 4]` to `[2, 1, 0, 3, 4]`. Two cold boots
from the promoted copy selected the candidate with fresh receipts. A reviewed
reversal and a working copy of the saved original VARS each booted the original
with fresh receipts and boot UUIDs. The tool refused a one-shot fingerprint and
a pending `BootNext` for promotion. The stalled run restored the original and
produced no staged promotion. Both runs preserved the original VARS and the
read-only backing disk. The native firmware and live-health parser tests passed.

The workspace is `~/.local/state/vinix/section18-slot-promotion.F7fscA`.
It retains the exact tools, source revisions, firmware copies, reviews,
boot receipts, QMP traces, and overlay backing chains. The verified sibling
`.inventory.json` has SHA-256
`a0cf0c1bfa24e9a91b5e66c3dbd25a0d6e694a9b5c76a9c68f6b0a9d032b198e`.

### Signed installed SSH qualification

Fixture revision `c7d408370` and workstation tools at `ac155bf61` passed
on x86-64 QEMU 11.1.3 TCG with OVMF. The signed builder completed all seven
installation and boot cases. It used the same retained kernel for both slots
and different signed release markers. The installed trial verified a fresh
candidate receipt and first-frame record on its owned serial connection.

Packaged PAM OpenSSH authenticated as UID 1000 and reported the same boot
UUID as the verified receipt. The observer accepted three responsive
samples over 8.414 seconds. The selector accepted three new samples over
8.502 seconds and selected the candidate ESP in its private template bank.
The selected and prepared VARS bytes matched the independent offline
promotion. Pausing the inherited compositor polls caused the next SSH
observation to refuse sample 1 as stalled. Both QEMU boots used the same
virtual network hardware. The one-shot VARS consumed `BootNext` and kept
the complete `BootOrder`. The reviewed original VARS and backing disk
retained their SHA-256 digests. The native live-health test passed.

The signed media and installed disk are retained in `signed` and the
serial, SSH, firmware and packet evidence in `qualified-pinned` under
`~/.local/state/vinix/section18-signed-ext2-ssh.Jlirlh`. Both adjacent
inventories passed complete read-back. The SHA-256 of
`signed.inventory.json` is
`e309bea4dec710fcffae242e4f3bdb3161b93f6bf139022792cf38f2c56528b3`.
The SHA-256 of `qualified-pinned.inventory.json` is
`c9cfe4f88d7f6251b09840365652d11a979d31e9592c8f7f5c5a45bc788637f9`.

### Managed template activation qualification

Use the same signed disk and selected template from the SSH fixture with a
workstation build of `vinix-vm`. Keep the fresh state path short enough for
QEMU's Unix sockets.

```sh
slot-runner --managed-template "$system_update" "$ovmf_tool" "$vinix_vm" \
  "$signed_state" "$ssh_trial_state" "$fresh_managed_state"
```

The manager at `0f7c63e0e` and fixture at `8d7c081c9` passed on x86-64 QEMU
11.1.3 TCG with the installed disk attached on SATA. The original guest
stayed online after a stale digest was refused. The manager received a guest
shutdown event, released the original instance, and booted the signed
candidate with the selected template. After selecting the retained original,
`start-template` cold-booted the original slot. All three boots returned
distinct readiness UUIDs and preserved the installed markers. The retained
templates and raw disk kept their original digests. A deliberate QEMU startup
failure restored the working firmware, and `qemu-img check` accepted the managed
disk. Twelve native test files and both static Linux staging builds passed.

The run, guest receipts, source patch, and build results are retained in
`~/.local/state/vinix/section18-vm.KwlvLk/run4`. The verified sibling
`run4.inventory.json` has SHA-256
`cb202f42df399382f553f3b1d6cc09748a74ba8d090b792994454c802597f460`.

### Managed slot trial and rollback qualification

Replay the signed installed disk and the original VARS from the SSH fixture.
Build `vinix-vm` and `vinix-system-update` for the workstation and use a short
fresh path for the trial's private Unix sockets.

```sh
slot-runner --managed-slot-trial "$system_update" "$ovmf_tool" "$vinix_vm" \
  "$signed_state" "$ssh_trial_state" "$fresh_managed_state"
```

The expiry case collects a signed first-frame receipt from the running
candidate and leaves the trial unconfirmed. The manager requests guest
powerdown and cold-boots the original slot with the original working VARS.
The confirmation case uses an ordinary account on the actual installed
OpenSSH server to confirm three responsive samples for the new boot. The
fixture waits past the trial deadline, then checks the retained firmware and
shuts down its guest. Both cases check fresh boot UUIDs and retained bytes.

The managed trial at `f914027ff` and confirmation tools through `2c81c0906`
passed on x86-64 QEMU 11.1.3 TCG. The unconfirmed candidate left after the
15-second deadline and the original returned a fresh signed receipt. The
confirmed candidate passed three pinned SSH samples as UID 1000 and remained
online beyond the 42-second deadline. Its normal firmware stayed unchanged.
The ordinary monitor remained usable during supervision. The template restart
and recovery fixture passed again. `qemu-img check` accepted both managed
disks, and all 16 native test files and both Linux staging builds passed.

The signed guest logs, builds, receipts and firmware state are retained in
`~/.local/state/vinix/section18-vmt.7GM8lo/supervised`. Its verified sibling
`supervised.inventory.json` has SHA-256
`d89db19d9764d90577c04700636448eb0a57732210d01bfb9dbe253143755571`.
The separate `regression` directory retains the template restart replay.
The verified `regression.inventory.json` has SHA-256
`13f21b3996d6bb0bd2ca1e30ce4023848c0ad894dbd3dae64245d252155af440`.

### Automatic SSH readiness qualification

Rebuild both signed slots with `--signed-ssh` so they contain the new
diagnostics boot helper and its `installed-ready` command. Run
`--boot-health-ssh` to obtain the pinned disk and original VARS inputs. The
automatic managed trial uses these inputs with the same test runner.

```sh
slot-runner --managed-slot-trial-ssh "$system_update" "$ovmf_tool" "$vinix_vm" \
  "$signed_state" "$ssh_trial_state" "$fresh_managed_state"
```

The candidate starts the packaged SSH server before the fixture drives the
first-frame console transition. The host independently checks that the
ordinary SSH account sees a pending result and runs the workstation command
with an incorrect host key. With the approved key, a test wrapper runs the
real SSH client and records the workstation's first pending response before
the runner sends the first-frame trigger. The workstation then obtains the
receipt through SSH and checks three health samples from that boot. The
host console carries fixture setup and the trigger. The trial confirmation
takes its readiness proof from pinned SSH. A separate unconfirmed candidate
exercises rollback.

The December 2, 2026 x86-64 TCG run built the signed ext2 fixtures from
`a78c4cf7e`, the workstation tool from `910b4f972` and the synchronized
runner from `475574eff`. The matching source landed in `c175a61b6`.
Both the independent SSH check and the workstation's first attempt returned
status 75 as UID 1000 before the first frame. The workstation refused the wrong
host key, then verified the candidate on its second readiness attempt and
collected three responsive samples over six seconds from the same boot. The
candidate stayed up past its 62-second deadline. The unconfirmed trial
returned to the original slot after its 15-second deadline, and the manual
confirmation replay passed with the same signed inputs. The original disk
and VARS hashes matched, and `qemu-img check` passed for both managed disks.

A concurrent run timed out waiting for QEMU to confirm guest shutdown
on the rollback leg. The manager preserved the running candidate until the
fixture retired it. The separate replay above completed both trial paths.
The 12 focused native V test files passed, including system update, managed
trial state, boot measurements, diagnostics and the alternate slot runner.
The specific descriptor-hashing regression and the rebuilt runner also passed.
[Guest readiness publication and boot ordering](../../docs/system-diagnostics.md#installed-readiness-qualification)

The package-core run passed 161 of 164 test files. The remaining three
passed when rerun with the pinned FFmpeg 8.0.1 archive and the native HTTPS
output fixture. The replay bundle includes both inputs and both logs.

The complete bundles and verified typed inventories are retained in
`~/.local/state/vinix/section18-auto-ready.IWKCV1`.

| Bundle and matching `.inventory.json` stem | Inventory SHA-256 |
| --- | --- |
| `signed` | `854000d2c4c2fb8d71c83d57cb806a60b433d31823c09ce08094818461799e10` |
| `ssh-trial` | `09c4affbfd40dec13ba359352ad2e8809f81cf8a4353638c7f005d7601c76117` |
| `managed-replay` | `6d619f6132ef4be1906574d8ba9a3d60a68ce1ebcc192947ca7695bb36730035` |
| `managed-manual` | `fd4a8a482bdc2d16fc562e3ad0f66dfc0c62dc6604c2113843a38f07f5ec8042` |
| `package-replay` | `8590e7d22109089cc5bbcb01c50ca30d736c15d5cf22ed4479eb36c4ee585999` |
