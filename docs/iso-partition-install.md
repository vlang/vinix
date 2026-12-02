# Install Vinix alongside another OS from the ISO

For a system image inside an existing Btrfs filesystem, see [Install in a
Btrfs subvolume](btrfs.md#install-in-a-subvolume).

Use an amd64 or arm64 Vinix ISO whose boot menu includes **Install Vinix on an
SSD partition (UEFI)**. Boot the ISO in 64-bit UEFI mode. The destination can
be an SSD or another disk supported by Vinix with 512-byte logical sectors
and a standard 128-entry GPT partition table.

1. Back up the destination disk. Using your current OS's partitioning tool,
   create two new partitions in unallocated space on the same disk:

   | GPT partition name | GPT type | Size |
   | --- | --- | --- |
   | `Vinix Boot` | EFI System (`EF00` in `sgdisk`) | Exactly 64 MiB |
   | `Vinix System` | Linux filesystem data (`8300` in `sgdisk`) | At least 4 GiB, or 16 GiB for apps |

   Enter the names in the GPT partition name field. Leave both partitions
   unformatted and empty. Keep any existing EFI System Partition used by
   another OS. If a newly created partition still contains old data, the
   installer refuses it until that partition has been cleared.
2. Boot the Vinix ISO or USB and choose **Install Vinix on an SSD partition
   (UEFI)** in Limine. The installer writes boot files to `Vinix Boot` and
   installs the writable system on `Vinix System`. It checks both GPT copies
   and requires one matching disk. If the install was interrupted, choose
   the same entry again using the original partitions.
3. When the desktop starts, shut down and detach the installer. In the UEFI
   boot menu, select the Vinix EFI partition or boot
   `EFI/BOOT/BOOTX64.EFI` (amd64) or `EFI/BOOT/BOOTAA64.EFI` (arm64) from
   `Vinix Boot`. Some firmware needs a boot entry added through its setup
   screen. The existing OS keeps its own boot files.

**Try Vinix (run from initramfs)** remains the default. Choose it for a
temporary session. Limine waits 15 seconds before starting it automatically.
Press an arrow key while the menu is visible to stop the countdown.

## Install a candidate alongside the current system

On a prepared GPT disk using the ext2 layout above, you can install a newer
release into a second pair of partitions and keep booting the current system.
First back up the data and verify the candidate release and ISO on your
workstation. [Signed system image review](system-update-review.md)

1. In unallocated space on the same disk, prepare two empty partitions.

   | GPT partition name | GPT type | Size |
   | --- | --- | --- |
   | `Vinix Boot B` | EFI System (`EF00` in `sgdisk`) | Exactly 64 MiB |
   | `Vinix System B` | Linux filesystem data (`8300` in `sgdisk`) | At least 4 GiB, or 16 GiB for apps |

2. Boot the candidate ISO in UEFI mode and choose **Install Vinix in the
   alternate system slot (UEFI)**. The installer checks both GPT copies,
   then writes the second EFI and system partitions. If the installation is
   interrupted, boot the original EFI partition to recover or retry from the
   same candidate installer with the same partition layout.
3. Remove the installer. In your firmware setup, boot
   `EFI/BOOT/BOOTX64.EFI` or `EFI/BOOT/BOOTAA64.EFI` from **Vinix Boot B**.
   If the firmware shows similar entries, use their partition paths or create
   a distinct boot entry for each partition. Choose **Vinix Boot** again to
   return to the original release.

Each EFI partition loads its own kernel and binds the boot to its corresponding
system partition. The two roots have independent accounts, applications, and
data. Back up and transfer the files you want to use in the new installation.
The alternate entry accepts an empty pair or a pending installation on that
same pair. Select the slot through the firmware menu or use the one-boot
procedure below for a supported VM. See the
[two-slot test](../tests/iso-alternate-install/README.md) for the tested layout.

## Try the candidate for one boot in x86-64 QEMU

Prepare the original and candidate ext2 installations and verify the signed
release before installation. In the VM's firmware setup, register an enabled
entry for each EFI partition's `EFI/BOOT/BOOTX64.EFI` and place the original
first in the persistent boot order. Record the GPT partition UUIDs of the
two ESPs. Detach the installer and shut down the VM before reviewing its
writable pflash image. [Signed system image review](system-update-review.md)

Build the workstation tool with V and review the VM's existing 528 KiB
authenticated-format OVMF VARS file. The JSON includes the file's SHA-256,
both ESP UUIDs, the full persistent `BootOrder` and the candidate boot
option ID. Copy `fingerprint` from the review after checking the selection.

```sh
v -cc cc -o /tmp/vinix-uefi-boot-once tools/uefi-boot-once
/tmp/vinix-uefi-boot-once review "$original_vars" "$current_esp" "$candidate_esp"
```

Stage to a fresh filename in a local directory you own that permits only
you to write and supports hard links and directory flushes.

```sh
/tmp/vinix-uefi-boot-once stage "$fingerprint" "$original_vars" \
    "$current_esp" "$candidate_esp" "$one_shot_vars"
```

Staging rechecks the reviewed input and creates a private mode `0600` copy.
It appends `BootNext` and preserves every other byte. An existing output file,
pending `BootNext`, ambiguous candidate entry, or incomplete firmware
transaction causes refusal. If publication succeeds and the directory flush
fails, inspect the new file before retrying. An interrupted command can leave
an unpublished `.vinix-boot-next-*` file in the destination directory.

Attach the copy as the VM's writable VARS pflash drive with the original
read-only OVMF code and installed disk. Firmware consumes `BootNext` before
starting the candidate. Verify the candidate's installed receipt on its first
boot if it starts. On the next start, keep the same writable VARS copy attached
and the VM boots the original from `BootOrder`. Reset the VM if the candidate
hangs. [UEFI load option processing](https://uefi.org/specs/UEFI/2.11/03_Boot_Manager.html#load-option-processing)

The signed installed-slot fixture can supervise a trial automatically. It
requires a verified installed receipt by a deadline and resets its own QEMU
guest on failure. After reset it verifies the original slot and its durable
marker. The readiness mode also requires current-boot first-frame evidence
for either outcome. [Supervised installed-slot trial](../tests/iso-alternate-install/README.md#supervised-installed-slot-trial) · [Supervised first-frame trial](../tests/iso-alternate-install/README.md#supervised-desktop-first-frame-trial)

A separate signed fixture also keeps sampling the session broker after the
first frame. It exercises a live polling stall followed by automatic
rollback and renewed desktop health on the original slot.
[Supervised live desktop trial](../tests/iso-alternate-install/README.md#supervised-live-desktop-trial)

## Promote a verified slot for future x86-64 QEMU boots

After verifying the candidate's installed receipt and checking that the desktop
responds, shut down the VM and retain the VARS file from the one-shot trial.
Use that file after OVMF has consumed `BootNext`. Keep the original VARS file
with the prior boot order. [Verify an installed UEFI slot](system-update-review.md#verify-an-installed-uefi-slot)

```sh
/tmp/vinix-uefi-boot-once review-promote "$trial_vars" "$current_esp" "$candidate_esp"
/tmp/vinix-uefi-boot-once stage-promote "$promotion_fingerprint" "$trial_vars" \
    "$current_esp" "$candidate_esp" "$promoted_vars"
```

Set `promotion_fingerprint` to the fingerprint printed by `review-promote`
after checking both UUIDs and the proposed `BootOrder`. Each slot must have
an enabled boot entry, and the candidate entry must appear in the existing
boot order. The new order starts with the candidate, followed by the former
default and the remaining entries in their previous relative order. Staging
publishes a private new VARS file in the same way as the one-shot command.
Attach that copy as the VM's writable pflash drive for future boots.

To recover the exact previous order, shut down the VM and attach a working
copy of the retained original VARS file. To keep firmware changes recorded
since promotion, review and stage another promotion from the current VARS
with the ESP arguments exchanged. The second method moves the original
slot to the front of the current order.

These commands support offline 528 KiB x86-64 QEMU/OVMF images with an idle
firmware write queue. Physical firmware and AArch64 firmware layouts
require separate qualification.
[Signed promotion fixture](../tests/iso-alternate-install/README.md#promote-a-live-verified-fixture-slot)

### Stage a promotion after checking live health

Keep a stable copy of the original VARS file before the one-shot trial.
Review that copy with `vinix-uefi-boot-once review-promote` and approve the
fingerprint after checking both EFI partition UUIDs and the proposed order.
The source must have both boot entries and an idle write queue. Use the
same reviewed copy throughout the following procedure.

While the candidate runs, collect its installed readiness receipt and
select its desktop owner from a fleet inventory. Then run the workstation
command with the signed review, ready receipt and firmware approval.
[Observe installed desktop health over SSH](system-update-review.md#observe-installed-desktop-health-over-ssh)

```sh
/tmp/vinix-system-update stage-healthy-promotion "$approved_fingerprint" \
    "$new_cache_dir" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit" \
    "$challenge" "$candidate_esp" "$previous_boot_id" ready.json \
    fleet.tsv desktop-host "$promotion_fingerprint" "$frozen_vars" \
    "$current_esp" "$promoted_vars"
```

The command checks the firmware approval before connecting and checks it
again after three responsive samples from the verified candidate boot.
It publishes a new private VARS file and prints the signed boot
measurement, sample receipts, proposed boot order and SHA-256 of the
staged file. If a check fails, the original boot order remains the
fallback. Shut down the VM before attaching a working copy of the
staged file for its next cold boot.
[Health-gated promotion qualification](../tests/installed-health-ssh/README.md)

### Select a retained template for the next launch

Keep one private template directory per VM. Seed it with the frozen
original VARS file and the source SHA-256 from its reviewed firmware
plan. The initial expected selection is `none`.

```sh
mkdir -m 700 "$template_bank"
/tmp/vinix-uefi-boot-once select-template "$template_bank" none \
    "$frozen_vars" "$frozen_sha" "$current_esp"
```

After a successful health-gated promotion, use its `firmware.sha256` as
`promoted_sha`. The old digest identifies the selection you approve
replacing. The tool checks the digest and default EFI partition before
atomically switching `boot-vars.fd` to the new retained template.
`selected-template` reports the checked selection.

```sh
/tmp/vinix-uefi-boot-once select-template "$template_bank" "$frozen_sha" \
    "$promoted_vars" "$promoted_sha" "$candidate_esp"
/tmp/vinix-uefi-boot-once selected-template "$template_bank"
/tmp/vinix-uefi-boot-once prepare-template "$template_bank" "$promoted_sha" \
    "$new_working_vars"
```

The directory holds read-only templates named by their SHA-256. Attach
the new private writable copy as the VARS drive when launching the VM.
Firmware changes during a VM run stay in that writable copy. Use a fresh
output name for every prepared copy. An outdated selection approval or
a missing or modified template produces an error.

To restore the old order after a failed trial, select the retained
original with the promoted digest as the expected current selection.
Prepare a writable copy of the restored template before relaunching.

```sh
/tmp/vinix-uefi-boot-once select-template "$template_bank" "$promoted_sha" \
    "$template_bank/vars-${frozen_sha}.fd" "$frozen_sha" "$current_esp"
/tmp/vinix-uefi-boot-once prepare-template "$template_bank" "$frozen_sha" \
    "$new_restored_vars"
```

[Template selection and recovery qualification](../tests/installed-health-ssh/README.md#template-selection-and-recovery-qualification)

### Verify health and select the next template

With the template directory seeded and the original promotion plan
approved, one command can check the candidate and select its promoted
template. Supply the same signed review and readiness receipt used for
live monitoring.

```sh
/tmp/vinix-system-update select-healthy-promotion "$approved_fingerprint" \
    "$new_cache_dir" "$allowed_signers" \
    x86_64 "$review_base_tag" "$expected_tag" "$expected_commit" \
    "$challenge" "$candidate_esp" "$previous_boot_id" ready.json \
    fleet.tsv desktop-host "$promotion_fingerprint" "$template_bank" \
    "$frozen_sha" "$current_esp"
```

The command checks the current selection and firmware approval before
contacting SSH. After three responsive samples on the approved installed
boot, it locks the directory, rechecks the selector and source bytes, and
retains and selects the promoted image. A stall or a changed selector
ends the operation with an error. The JSON result records the health
samples, firmware review, and previous and selected digests.

Use `template.selected.sha256` with `prepare-template` for the next
launch. The previous template remains available for reviewed recovery.
[Managed QEMU template activation](../tools/development/virtual-machines.md#activate-a-reviewed-ovmf-template)
[Combined health and template qualification](../tests/installed-health-ssh/README.md#combined-health-and-template-qualification)

For a managed VM, use the original working VARS to run a timed one-shot
candidate before persistent promotion.
[Managed slot trial](../tools/development/virtual-machines.md#try-an-installed-slot-with-a-fallback-deadline)
