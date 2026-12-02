# Managed QEMU virtual machines

`vinix-vm` creates a private qcow2 disk from a raw guest image or provisions a
blank disk for an installer. Each VM has a separate firmware-variable image,
QMP socket, serial log and execution log. It supports x86_64 and AArch64 QEMU
machines, 64 MiB to 64 GiB of memory and 1 to 64 virtual CPUs, subject to
available host resources and QEMU support.

```
v -enable-globals -gc none -cc gcc -o vinix-vm tools/development/vm.v
./vinix-vm init vm.json /home/developer/vm-state
./vinix-vm start /home/developer/vm-state
```

The manager stays in the foreground and owns QEMU until it exits. From another
terminal, use `status`, `pause`, `resume`, `reset`, `shutdown`, or `stop` followed
by the state path. `shutdown` requests guest powerdown; `stop` quits QEMU and
can interrupt guest writes. SIGINT/SIGTERM request powerdown, wait five seconds,
then quit and retire the owned process group. Exit status is saved in
`exit.json`. A file lock prevents a second manager or offline snapshot operation
from opening a running VM. A failed or killed manager never signals a saved PID.

A monitor, agent or serial endpoint that still accepts connections blocks
restart and every offline snapshot operation, including recovery, even after
the manager has died. The one-second transport probe treats a silent or
malformed service as occupied. Only a missing socket or an
explicit connection refusal counts as inactive. Other connection errors and
timeouts keep the operation blocked. Unexpected files, directories and symlinks
at `qmp.sock`, `agent.sock` or `serial.sock` are preserved for inspection. Use the
existing monitor to stop a surviving VM; an unresponsive monitor requires
manual inspection. The agent and serial endpoint checks also run if the monitor
path is absent.

Startup takes the agent-query lease and then the VM lease before checking or
replacing endpoints. An active query refuses startup before sockets or
execution logs are changed. Queries are refused while QEMU initializes its
channels. After a successful QMP status check, startup verifies that enabled
agent and serial sockets exist and belong to the caller. It then releases the
query lease while retaining the VM lease. Cancellation, child failure and spawn
errors also release the query lease. Startup can remove an abandoned socket
after an explicit connection refusal.

### Activate a reviewed OVMF template

For an x86-64 VM with a [reviewed template selection](../../docs/iso-partition-install.md#verify-health-and-select-the-next-template),
pass the per-VM bank and the approved `template.selected.sha256`. Use
`start-template` when the VM is stopped and `restart-template` when it is running.
Set `"disk_bus": "sata"` in the configuration of a managed x86-64 Vinix
installation so its kernel can discover the installed disk. The default bus
for configurations that omit `disk_bus` is VirtIO.

```sh
./vinix-vm start-template "$vm_state" "$template_bank" "$selected_sha256"
./vinix-vm restart-template "$vm_state" "$template_bank" "$selected_sha256"
```

`restart-template` checks the selected bytes before sending a virtual power
button press. It waits up to 30 seconds for a guest shutdown event and the
previous manager to release the VM lease. A reset, host stop, or timeout ends
the command with an error. The guest may complete the requested shutdown after
a timeout. The command checks the selection again before launching.

Both commands prepare a private writable `vars.fd` and keep the replaced working
file at `vars.previous.fd`. If QEMU fails before its monitor and configured
channels are ready, the manager restores the replaced working file. The new
manager runs in the foreground. Once it starts, ordinary `start` reuses its
writable variables. The template bank keeps the approved copies for later
recovery. Verify the new guest boot using a fresh signed readiness receipt.

### Try an installed slot with a fallback deadline

On a stopped x86-64 Vinix VM, review the existing `vars.fd` and both EFI
partition UUIDs. Record the previous kernel boot UUID before shutting down the
original slot. Pass the approved firmware fingerprint and a deadline of 1 to
240 seconds, including startup and health checks.

```sh
vinix-uefi-boot-once review "$vm_state/vars.fd" "$original_esp" "$candidate_esp"
vinix-vm trial-slot "$vm_state" "$firmware_fingerprint" "$original_esp" \
  "$candidate_esp" "$previous_boot_id" 90
```

The manager retains the VM lease while running the candidate with `BootNext`
in a private VARS copy. It writes `slot-trial.json` with the challenge and
deadline and keeps the candidate logs in `serial-slot-trial.log` and
`qemu-slot-trial.log`. `vinix-system-update confirm-managed-trial-ssh` collects
the first-frame receipt and health samples from the desktop account's pinned
SSH endpoint when the installed guest includes the readiness command. The
workstation also accepts a receipt collected through a trusted guest root
console. [Confirm a managed VM trial](../../docs/system-update-review.md#confirm-a-managed-vm-trial)

The manager uses its own QMP connection for trial shutdown. The ordinary
monitor remains available for status and operator control.

If the candidate exits unconfirmed, the manager cold-boots the original slot.
At the deadline, the manager requests guest powerdown, waits for QEMU to exit,
then checks the original firmware digest and boots with the original working
file. If the running guest cannot complete shutdown, the manager keeps it
under supervision and waits for its exit. The deadline path uses graceful
shutdown. Send SIGINT or SIGTERM to the manager to cancel the entire trial.

Confirmation keeps the candidate running for this boot. A later normal
start uses `vars.fd` and its original boot order. Review and apply a
[persistent template selection](../../docs/iso-partition-install.md#verify-health-and-select-the-next-template)
when ready to promote the candidate.

### Configure a VM

Example configuration (supply actual hashes from `vinix-build hash`):

```json
{
  "schema": 1,
  "architecture": "aarch64",
  "accelerator": "tcg",
  "memory_mib": 2048,
  "cpus": 2,
  "qemu": {"path": "/usr/bin/qemu-system-aarch64", "sha256": "QEMU_HASH"},
  "qemu_img": {"path": "/usr/bin/qemu-img", "sha256": "QEMU_IMG_HASH"},
  "disk": {"path": "/home/developer/vinix-guest.img", "sha256": "RAW_IMAGE_HASH"},
  "firmware_code": {"path": "/usr/share/qemu/edk2-aarch64-code.fd", "sha256": "CODE_HASH"},
  "firmware_vars": {"path": "/usr/share/qemu/edk2-arm-vars.fd", "sha256": "VARS_HASH"},
  "jit": true,
  "network": true,
  "ssh_port": 2222,
  "shared_directory": "/home/developer/shared",
  "guest_agent": true,
  "start_paused": false
}
```

Select `kvm` on a compatible Linux host or `hvf` on a compatible macOS host to
request hardware acceleration. Failure to initialize that accelerator is an
error; the manager does not select TCG as a fallback. Installed Vinix currently
needs `tcg`: `/dev/kvm` is absent and its small native Intel hypervisor cannot
run QEMU. `jit: true` requests Vinix's existing `VINIX_ALLOW_WX` execution mode;
the kernel still requires an administrator-authorized executable mount. The
manager never modifies mount policy, identities, capabilities or device access.

## Install from an ISO

For a fresh guest, replace `disk` in the configuration with the desired sparse
disk size. Add the absolute path and SHA-256 of a bootable UEFI ISO that matches
the guest architecture. Enable the serial console for interactive access.

```json
  "disk_size_mib": 8192,
  "installer_iso": {"path": "/home/developer/alpine.iso", "sha256": "ISO_HASH"},
  "serial_console": true
```

`disk_size_mib` accepts 64 to 4,194,304 MiB. An existing raw disk pin can also
be used with an installer ISO for recovery. `init` imports the ISO into the
private state directory and verifies that copy. `start-install` verifies the
copy again and presents it to the guest as a read-only virtio-SCSI CD-ROM with
boot priority over the existing virtio disk. For a serial install, select media
with both guest storage drivers and serial support in its bootloader and installer.
[QEMU device boot order](https://www.qemu.org/docs/master/system/bootindex.html)

```
./vinix-vm init vm.json /home/developer/vm-state
./vinix-vm start-install /home/developer/vm-state
```

Connect to the VM's serial port from a second terminal with a Unix-socket client.
For example, `socat STDIO,raw,echo=0 UNIX-CONNECT:/home/developer/vm-state/serial.sock`
provides interactive input and output. `nc -U /home/developer/vm-state/serial.sock`
can be used for a line-oriented console. The socket is inside the caller's
private state directory, and QEMU writes serial output to `serial.log` even
when no client is attached. Some guests require explicit serial boot arguments,
for example `console=ttyS0,115200` with the x86_64 Alpine 3.22.2 installer.

After the installer shuts down or reboots the VM, use `vinix-vm start STATE`
to boot the installed disk with the CD-ROM detached. You can delete the state
directory's `installer.iso` when you no longer need `start-install`. The serial
console is available in both start modes, with login handled by the guest OS.

On 1 December 2026, QEMU 11.1.3 booted the published Alpine Standard 3.22.2
ISOs and accepted serial input at an interactive root shell on AArch64 HVF and
x86_64 TCG on a Darwin ARM host. On AArch64, `setup-disk -s 0 -m sys /dev/vda`
installed Alpine to the managed 2 GiB qcow2. With the ISO removed from the VM
directory, `start` booted twice, mounted `/dev/vda2` as writable ext4 and
retained a file written in the first disk boot. The guest saw no optical drive
on either disk boot. The x86_64 guest confirmed a read-only ISO mount and a
visible virtio target disk. The host regression also checks bad disk sizes,
pinned media, refusal of altered or symlinked media, QMP read-only attachment,
and preservation of occupied consoles across starts and snapshots. Linux
ELF64 cross-staging passed for both architectures. The x86_64 installed-disk
boot remains open.
[Alpine AArch64 releases](https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/aarch64/),
[Alpine x86_64 releases](https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/x86_64/)

The checksummed result bundle is at
`/Users/alex/.cache/vinix-vm-install-20261201` with base revision, changed-source
hashes, serial transcripts, image check and staging receipts. Its `SHA256SUMS`
hash is `00419883234ca557d42cde30bb349a6831bb97b5e7670150f672536fa2c1bb83`.

### Vinix-hosted AArch64 installer

The QEMU system layer stages both the emulator and `qemu-img` from the same
Alpine package closure. Both binaries from Alpine
3.21 revision `9.1.2-r1` passed the stage and ELF checks. The Vinix-hosted
control booted the 28 November release kernel under HVF and ran the staged
emulator under TCG inside Vinix. The fixture verified that an unapproved JIT
exec failed for UID/GID 1000. A read-only bind mount then authorized JIT for
the emulator directory. The ordinary account ran `vinix-vm init` to create
the private 2 GiB disk and `start-install` to boot Alpine 3.22.2. The fixture
logged in on the serial socket, verified the target disk and ISO content, and
stopped QEMU through `vinix-vm stop`. This check covers the installer boot
inside an initramfs-booted Vinix host. The
[installed-host fixture](../../tests/development/vm-installed-host.md)
also installed Alpine under TCG and verified the nested disk across a cold
boot of both guests. Native hardware acceleration remains open.
[QEMU system layer](../../docs/qemu-nested.md)

The retained bundle at `/Users/alex/.cache/vinix-vm-native-20261201` has the
release kernel and runtime pins, configuration, package inventory and boot
transcript. Its `SHA256SUMS` hash is
`e2218fbd5470c7e70ecee1982c44a95a5d8d79c7d7d565f17d7d43ddd3c74431`.

The two host initramfs inputs were restored byte for byte from the boot ISO
and a Zstandard delta. The ISO, delta and restoration instructions are retained
at `/Users/alex/.local/state/vinix/section17-arm-vm-initramfs-archive-20261201`.
The archive's `SHA256SUMS` hash is
`dab2aa0e9c1d4dc9119cc490e4e13fa7fa0d05919b16a5d7eaec3ddd81bd3176`.

The disk-install fixture supplies a signed Alpine package repository through
a read-only 9p mount. The installer serves that mount on its own loopback
interface so Alpine's target-root APK transaction can fetch packages with
both QEMU network adapters disabled. The first attempt created the ext4
root, installed ARM64 EFI GRUB and generated the installed initramfs, then
reported that the staged repository lacked `openssl-3.5.9-r2`. The stager
now includes `openssl` and `ssl_client` from the live package world.

On 1 December 2026, UID/GID 1000 installed Alpine on the 2 GiB qcow2 with the
corrected closure and let the installer power down. Both subsequent starts
mounted `/dev/vda2` as writable ext4 and confirmed the optical drive was
absent. The first start wrote a receipt and powered down. The second found
the receipt and powered down, then `qemu-img check` passed. The live installer
reported a RAM-root remount warning during its poweroff.

The retry used fixture revision `1b47dfcb9b46442a89e122129f052e9e157535d6`.
The boot media, package pins and serial transcripts for both runs are retained
at `/Users/alex/.cache/vinix-vm-native-disk-20261201`. The retry's
`delta-result.sha256` hash is
`665909e36089f91fd2c72a3b37a99120835a6bbee3b9267242c91c747d62dbf9`.

To run the installer and disk-boot check, provide a fresh directory in
`VM_CHECK`, a built AArch64 Vinix kernel directory in `VM_CHECK_KERNEL`, a
verified Alpine Standard 3.22.2 AArch64 ISO in `VM_CHECK_ISO` and the V process
runtime source `vlib/os/execute_capture_nix.c` in `VM_CHECK_V_RUNTIME`.

```sh
VINIX_QEMU_SYSTEM_BUILD_DIR="$VM_CHECK/qemu" ./scripts/build-qemu-system-aarch64.sh
v -gc none -cc cc run tools/development/stage.v aarch64 "$VM_CHECK/development"

VM_CHECK_ROOT="$VM_CHECK/qemu/staging"
mkdir -p "$VM_CHECK_ROOT"/{opt/qemu,home/developer,dev,proc,sys,run,tmp,sbin}
chmod 1777 "$VM_CHECK_ROOT/tmp"
install -m755 "$VM_CHECK_ROOT/usr/bin/qemu-system-aarch64" "$VM_CHECK_ROOT/opt/qemu/"
install -m755 "$VM_CHECK/development/usr/bin/vinix-vm" "$VM_CHECK_ROOT/usr/bin/"
install -m644 "$VM_CHECK_ISO" "$VM_CHECK_ROOT/opt/installer.iso"
v -cc cc run tools/development/vmfixture/native-repository.v "$VM_CHECK_ROOT/opt/packages"
(cd "$VM_CHECK_ROOT/opt/packages" && shasum -a 256 -c SHA256SUMS)
v -nocache -gc none -cc cc run tools/development/vmfixture/native-config.v "$VM_CHECK_ROOT"
COPYFILE_DISABLE=1 tar --format=ustar -cf "$VM_CHECK/rootfs.tar" -C "$VM_CHECK_ROOT" .

v -os linux -arch arm64 -nocache -gc none -d no_backtrace -d no_segfault_handler \
  -path '@vlib|@vmodules|.|tests/kernel-gaps' \
  -o "$VM_CHECK/native-install.c" tools/development/vmfixture/native-install.v
aarch64-linux-musl-gcc -static -O2 -std=gnu11 -D_GNU_SOURCE \
  "$VM_CHECK/native-install.c" "$VM_CHECK_V_RUNTIME" -o "$VM_CHECK/native-install" -lm -lpthread
VINIX_QEMU_NETWORK=0 VINIX_QEMU_SMP=2 ./tests/docker/run_vm --no-build \
  --kernel-dir "$VM_CHECK_KERNEL" --state-dir "$VM_CHECK/boot" --mem 4096 --timeout 1100 \
  --init "$VM_CHECK/native-install" --initramfs "$VM_CHECK/rootfs.tar" \
  --pass-marker 'NATIVE VM DISK INSTALL PASS' --fail-marker 'NATIVE VM INSTALL BOOT FAIL'
```

The package stager selects an ARM64 closure from Alpine v3.22 `main` and
records its checksums. Reuse a retained package directory to replay the exact
same package versions. For the shorter installer-boot control, skip the two
package staging lines and select `NATIVE VM INSTALL BOOT PASS` with a 240-second
deadline. [Alpine package repository](https://dl-cdn.alpinelinux.org/alpine/v3.22/main/aarch64/)

## Networking, file sharing and guest queries

Network access is disabled unless `network` is true. User-mode networking needs
no tap device or root. Optional SSH forwarding binds only to 127.0.0.1; SSH
authentication and the guest server remain the guest's responsibility. The
shared directory is explicitly selected and exposed read-only through virtio-9p.
Vinix guests can mount the export with the native 9p driver. The managed
read-only qualification covers both architectures. [Vinix guest share check](#vinix-guest-share-check)
The guest-agent option creates a private `agent.sock` endpoint connected to
`org.qemu.guest_agent.0`; a Linux guest can run its packaged `qemu-ga` there.
This command does not expose remote control, inject credentials, or install
guest software. No guest-agent implementation for Vinix is claimed.

With that transport enabled and a running guest agent, query it from the host:

```
./vinix-vm guest-ping /home/developer/vm-state
./vinix-vm guest-info /home/developer/vm-state
./vinix-vm guest-osinfo /home/developer/vm-state
./vinix-vm guest-network /home/developer/vm-state
```

These commands return JSON for agent health, agent version/capabilities,
guest OS details and guest interfaces respectively. Integer counters retain
their exact values. Each exchange has a five-second socket deadline, a 1 MiB
total receive budget including discarded stale data, and a JSON nesting limit
of 64. Missing, disabled, paused or unresponsive agents fail without starting
the VM or changing its configuration. Guest policy errors are returned to the
caller. No arbitrary RPC, guest execution, file access, freeze, password change
or time adjustment is exposed by this CLI.

The client follows QEMU's
[guest-agent synchronization protocol](https://www.qemu.org/docs/master/interop/qemu-ga-ref.html#command-guest-sync-delimited):
it sends a reset sentinel and a random integer nonce, discards stale data until
the delimited nonce response, then correlates the query response by transaction
ID. Every query opens a fresh connection and resynchronizes after earlier
timeouts. A persistent private `agent.lock` serializes query processes and
startup channel replacement without taking the running VM's lock for queries.
Older state directories acquire that file on their first start or query.
The endpoint must be a socket owned by the calling user;
symlinks and nonprivate state or lock files are refused.

The guest administrator must install and authorize its agent. The manager's
allowlist does not change the agent's own policy or restrict other clients
that already have access to the private socket. For an administrator-selected
read-only agent policy, QEMU supports an explicit
[RPC allowlist](https://www.qemu.org/docs/master/interop/qemu-ga.html#cmdoption-qemu-ga-a)
containing `guest-sync-delimited`, `guest-ping`, `guest-info`,
`guest-get-osinfo` and `guest-network-get-interfaces`. Availability of those
queries depends on the guest's agent and platform. No guest-side permissions
are granted by invoking these commands.

While the VM is stopped:

```
./vinix-vm snapshot-create /home/developer/vm-state before-update
./vinix-vm snapshot-restore /home/developer/vm-state before-update
./vinix-vm snapshot-delete /home/developer/vm-state before-update
```

Snapshots pair qcow2 disk state with a hashed copy of the VM's firmware variables.
They do not save RAM or running devices. A pending-operation receipt blocks
startup if the operation fails or is interrupted. Recover it while stopped:

```
./vinix-vm snapshot-recover /home/developer/vm-state
```

Recovery uses the same private-state, pinned-tool, offline and ownership-lock
checks as ordinary snapshot operations. Pending journals store the action,
snapshot name, firmware hash and backend identity. The manager syncs a new
firmware sidecar, its directory, and the pending journal before invoking
`qemu-img`. A journal or manifest is published by syncing a temporary file,
renaming it into place, and syncing the containing directory. After the backend
returns successfully, the manager syncs the qcow2 file before completing the
paired firmware operation. It syncs final metadata before clearing the journal
and syncing the state directory again. [Linux fsync manual](https://man7.org/linux/man-pages/man2/fsync.2.html)

Once the journal is published, a failure before its removal preserves the
recovery intent and any saved firmware needed to replay it, including after
a backend change. Recovery syncs the existing intent before replaying it and
logs separately to `snapshot-recover.log`, preserving the original
`snapshot.log`. If flushing a new creation sidecar or its unpublished journal
fails, the manager tries to remove the new sidecar and sync its directory so
the name can be retried.

Before replay or cleanup, recovery runs the pinned tool's
[consistency check](https://www.qemu.org/docs/master/tools/qemu-img.html#cmdoption-qemu-img-arg-check)
without repair options, with a 300-second deadline and diagnostics in
`snapshot-check.log`. Any nonzero status keeps the operation blocked; this
includes leaked clusters as well as corrupt or unreadable images.

Recovery reapplies a verified restore target before replacing the firmware
variables, or finishes a deletion whose matching backend may already be gone.
It tolerates interrupted sidecar cleanup and repeated restore failures. For
creation, it finishes manifest publication only if the journal already records
the new backend identity. If creation never produced a named backend, it
abandons the preparation and removes its verified firmware copy. If the backend
exists but its identity was never recorded, recovery refuses to adopt it.
Changed firmware, conflicting manifests, ambiguous names and replaced backend
identities also refuse recovery while retaining the evidence. Legacy pending
markers without the new journal fields require manual recovery; legacy
completed snapshot receipts remain readable.

For these refused cases, inspect `snapshot.pending.json`, `snapshot.log`, the
qcow2 snapshot list and the preserved variable images; establish the selected
disk/vars pair before removing the marker. A preparation interrupted before
the first journal publication may also leave an orphan sidecar for inspection.
Disk, variables and receipts are separate files. Power-loss recovery depends
on the storage stack honoring flushes and on qcow2 consistency. Hardware
power-loss qualification and repair of corrupt qcow2 images remain open.
Snapshot creation requires a fresh name. Initialization requires a new state
directory and preserves the source image.

Snapshot restoration resolves the exact name in `qemu-img info` JSON to one
unique internal ID before preparing variables or publishing a pending operation.
This keeps numeric names usable: qcow2's
[restore lookup](https://github.com/qemu/qemu/blob/v11.1.0/block/qcow2-snapshot.c#L573)
tries IDs before names, so passing a numeric name directly could restore another
snapshot's disk while loading the intended variables. Existing snapshot receipts
remain compatible. Missing or duplicate names, invalid/duplicate IDs and failed
inventory commands refuse restoration before changing disk or variables.
Snapshot operations inspect the disk through the pinned image tool under the
offline lock. Inventory commands have a 30-second deadline and a 1 MiB output
limit. `snapshot-info.json` and `snapshot-info.log`
retain the successful inventory and command diagnostics.

New receipts also record `disk_identity`, a SHA-256 of the snapshot's ID,
name and creation seconds/nanoseconds from QEMU's
[snapshot metadata](https://github.com/qemu/qemu/blob/v11.1.0/qapi/block-core.json#L13).
Restore and deletion compare that identity before preparing variables or a
pending operation. A deleted and recreated backend snapshot cannot silently
reuse the old firmware sidecar, even when qcow2 recycles its ID. Creation
refuses a backend name that already exists without sidecars; deletion refuses
duplicate names. Successful creation records identity only after inspecting
the new backend snapshot. A failed final inspection leaves the pending marker
and copied variables for recovery.

Legacy receipts without `disk_identity` retain exact-name lookup and firmware
hash checks; their original backend identity cannot be established retroactively.
The binding detects metadata replacement rather than hashing the snapshot's
disk contents. Managed operations share the offline lease; concurrent external
image editing remains outside this protocol. To replace a managed snapshot,
delete and recreate it through the manager while the VM is stopped.

State must be owned by the calling user with mode 0700. QEMU option paths must
be absolute and contain no comma or newline; state paths are limited to 80 bytes
for Unix sockets. Start requires the originally pinned QEMU executable. Import
checks all pinned inputs before and after copying/conversion. Firmware templates
and raw images can be removed after import.

`v -enable-globals -cc cc test tools/development/vmcore` exercises real QEMU:
two CPUs, pause/resume/status/quit, concurrent-start and live-snapshot refusal,
disk write/restore, paired firmware restore and independent VM variables.
Set `VINIX_VM_TEST_FIRMWARE` to the QEMU firmware directory if needed. The
lifecycle and installer tests copy firmware into `/tmp` by default. Set
`VINIX_VM_TEST_TMPDIR` to a short absolute directory on a volume with room
for the firmware copies and Unix sockets. These host tests cover QEMU command
and state handling. See QEMU's [QMP specification](https://www.qemu.org/docs/master/interop/qmp-spec.html)
and [image tool documentation](https://www.qemu.org/docs/master/tools/qemu-img.html).

On 15 October 2026 the snapshot-identity regressions reproduced wrong disk
restoration and an accepted missing name against the previous implementation.
The corrected complete `vmcore` suite passed on the Darwin ARM host with
QEMU 11.1.1 and V `be2eb40`. Real qcow2 tests distinguish the disk bytes and
firmware variables of `anchor`, `1` and `2`, restore each pair, and retain the
other snapshot after deletion. Missing/duplicate names and an unreadable
inventory preserve disk/variables without leaving a pending marker or temporary
variable image. Metadata checks also cover malformed JSON, incorrect formats,
empty/NUL-containing IDs and duplicate IDs. The existing real QEMU lifecycle,
locking, live-snapshot refusal and independent-variable checks also passed.

The subsequent snapshot-binding regressions reproduced duplicate backend
creation, ambiguous deletion and stale-sidecar acceptance after a real qcow2
ID was recycled. The complete host `vmcore` suite then passed with identity
binding on the same QEMU/V versions. Refused operations preserve the exact
disk hash, current variables, existing sidecars and manifest, and leave no
new pending marker or temporary variable image. Legacy receipt restoration,
numeric names, ordinary snapshot round trips and the existing QEMU lifecycle
checks also pass. At that stage, power-loss and snapshot qualification on
Vinix-hosted QEMU remained separate work.

The subsequent host recovery checks reproduced loss of the saved firmware
copy after a real successful creation followed by an injected command failure.
The corrected checks use a V delegate around real `qemu-img` to fail before or
after create/restore/delete, repeat a failed restore recovery, and interrupt
manifest publication and sidecar cleanup. Recovery verifies both the disk bytes
and firmware pair for numeric names. Missing/changed metadata, firmware and
manifests, legacy journals, and unresolved creation identity remain blocked.
Failed image checks, changed tool pins and nonprivate state also refuse recovery.
The real QEMU lifecycle test also checks that recovery refuses a running VM.
The complete host `vmcore` suite passed on the same QEMU/V versions. The
updated CLI also cross-compiled and linked as static Linux ELF64 for AArch64
and x86_64, with both machine IDs checked. Build logs, source/compiler/binary
hashes and the receipt are retained locally in
`/tmp/vinix-vm-recovery-build-51315`; those cross-builds do not establish
installed-Vinix execution or guest OS qualification.

The monitor-liveness regression reproduced acceptance of a listening socket
that never sent its QMP greeting. The corrected host VM and QMP suites passed
on the same QEMU/V versions. Restart and all four snapshot operations preserve
the socket inode, disk, firmware, logs and pending marker while that listener is
occupied. Missing/refused sockets pass the offline guard; unexpected
monitor paths and access errors refuse without being treated as stale. One
hundred successful, failed and cancelled transport probes retain their exact
descriptor baseline. A real QEMU run kills its owning manager, confirms the
record lock is released, and still refuses replacement and snapshots while
preserving monitor control and disk/firmware hashes. It stops that VM through
QMP and waits for the image lock to be released, without signaling a saved
QEMU PID. These remain host lifecycle checks rather than Vinix-hosted QEMU
acceptance.
The updated CLI also builds as static Linux ELF64 for AArch64 and x86_64.
The checked machine IDs, source/compiler/binary hashes and build logs are
retained locally in `/tmp/vinix-vm-monitor-build-62727`.

Host guest-query checks use V protocol fixtures to exercise stale/partial
output, wrong synchronization nonces, transaction correlation, exact 64-bit
counters, agent policy errors, closure, deadlines, cancellation, and byte/JSON
depth limits. The public CLI also checks concurrent-query refusal, queries
while the VM lease is held, unchanged disk/firmware/pending files, disabled
transport, nonprivate state/locks and unsafe endpoint paths. The real QEMU
lifecycle fixture enables the virtio-serial agent channel and verifies its
socket, alongside the existing lifecycle and snapshot checks. These fixtures
do not qualify a packaged `qemu-ga` inside a guest or provide Vinix's missing
guest-side virtio-serial driver and agent.
All eight host VM/QMP test files passed on 15 October 2026 with QEMU 11.1.1
and V `be2eb40`. The updated CLI cross-compiled and linked as static Linux
ELF64 for AArch64 and x86_64; both machine IDs were checked. Source/compiler/
binary hashes, logs and the build receipt are retained locally in
`/tmp/vinix-vm-guest-build-86620`.

The channel-lifetime regression reproduced acceptance of a reachable agent
socket when `qmp.sock` was absent. Both endpoints now receive the same offline
guard checks, including unexpected files and links. A V startup barrier also
checks that an active query prevents removal of abandoned socket inodes and
changes to images/logs, and that guest queries stay blocked before QEMU starts.
It then exercises real QEMU readiness and verifies the query lease becomes
available while QEMU remains alive. Early child exit, SIGTERM during
startup and a nonexecutable emulator all release both leases. No saved QEMU
PID is signaled. These remain host protocol and lifecycle checks; packaged
guest-agent and installed-Vinix VM qualification are separate gates.
All nine host VM/QMP test files pass with QEMU 11.1.1 and V `be2eb40`.
The updated CLI also builds as static Linux ELF64 for AArch64 and x86_64,
with both machine IDs checked. Source/compiler/binary hashes, logs and the
receipt are retained locally in `/tmp/vinix-vm-channels-build-29279`.

## Offline snapshot flush qualification

On 2 December 2026 all seven `vmcore` test files passed on Darwin ARM64 with
QEMU 11.1.3. The recovery regression records create's file and directory flush
order. A failed firmware flush cleared the unpublished sidecar and allowed a
retry. An injected journal directory flush failure left the pending record
visible and the real qcow2 snapshot list empty. An injected qcow2 flush failure
after applying a restore preserved the current firmware and blocked startup.
An injected directory flush failure after replacing the firmware preserved the
pending record. A subsequent recovery restored the paired disk bytes and
firmware and removed the record. The manager also cross-linked as static ELF64
for ARM64 and x86-64 Linux.

The installed ARM64 trial found that bundled QEMU 9.1.2 rejects `-f` for its
snapshot subcommand. The manager uses the version's `--image-opts` syntax
to select a local qcow2 image explicitly. [QEMU 9.1.2 command definitions](https://github.com/qemu/qemu/blob/v9.1.2/qemu-img-cmds.hx#L72-L75)

The [installed guest fixture](../../tests/development/vm-snapshot-guest/main.v)
then passed on the ARM64 Vinix partition installer from `dd52d6868` under QEMU
11.1.3 HVF. UID/GID 1000 created a snapshot with native `qemu-img` 9.1.2,
changed the current firmware variables, and restored the original firmware hash.
A second disk-only boot verified the saved pair and deleted the snapshot.
Native and host `qemu-img check` passed. Readback from the closed VJFS disk
confirmed the exact original firmware bytes and an empty snapshot directory.

The manager was built from `ba58bf261` with the snapshot patch retained in
`/Users/alex/.local/state/vinix/section17-vm-snapshot-sync-20261202/qualification`.
The bundle includes replay commands, source changes, test logs, both boot
images, compressed installed disks and the native readback. All 55 entries in
`SHA256SUMS` verified. The manifest SHA-256 is
`c8b0040be34b8b4e1e3d414715ea0741bc4a5d50bdc2b5fb52f4d64ac2ebbdd1`.

## Alpine guest integration check

The qualification runner boots a pinned Alpine Standard 3.22.2 ISO through
`vinix-vm`. It installs Alpine's signed OpenSSH and QEMU guest-agent packages
from the read-only share without using the guest network for installation.
The guest verifies the share contents and gets `EROFS` when it attempts a
write. The runner checks that the real guest agent enables exactly the five
configured read-only RPCs and returns Alpine OS and interface details. It then
uses a test key and a pinned SSH host key to log in as `vmcheck` through the
loopback forward and read the same file.

Choose `ARCH` (`aarch64` or `x86_64`), `ACCEL`, `FIRMWARE_DIR`, the verified
`ALPINE_ISO` and its `ISO_SHA256`. Use a short writable `VM_QUALIFY` directory
with room for an ISO copy and writable firmware state.

```sh
v -cc cc run tools/development/vmfixture/native-repository.v \
  "$VM_QUALIFY/repo" --guest "$ARCH"
(cd "$VM_QUALIFY/repo" && shasum -a 256 -c SHA256SUMS)
v -enable-globals -cc cc run tools/development/qualify-vm.v \
  "$ARCH" "$ACCEL" "$FIRMWARE_DIR" "$ALPINE_ISO" "$ISO_SHA256" \
  "$VM_QUALIFY/repo" "$VM_QUALIFY/run"
```

Use a retained repository to replay exact APK versions. The run directory
contains the serial transcript, four agent replies and the SSH readback.
[Alpine release media](https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/)

On 1 December 2026, the check passed on macOS with QEMU 11.1.3 under HVF for
AArch64 and TCG for x86-64. Both used QEMU guest agent `10.0.0-r1` and OpenSSH
`10.0_p1-r11` from the signed Alpine repositories. Four host QMP and APK
resolver test files also passed. The run used source `a516f86498ebbbc4c2bbe10eae521bbfb1899e3a`.
The ISO pins, signed packages, VM configuration, transcripts and readbacks are
retained under `/Users/alex/.local/state/vinix/section17-vm-integration-20261201`.
All 74 files matched `SHA256SUMS`, whose SHA-256 is
`ef2ca9e461fc7399b68457b821a76ab30b88560ebd423a13ee875ee710eaf190`.

## Vinix guest share check

The test builds a small fixture ISO from a pinned Vinix kernel and boots it
through `vinix-vm start-install`. It mounts `vinix-share` through the guest's
native driver. A child with UID/GID 1000 reads the host file, then receives
`EROFS` on truncate and create. The guest requests a writable mount and the
fixture directory allows writes, so the refusals exercise the export's policy.
The host edits the original file in place and the child sees the new bytes on
its existing descriptor. The guest closes the descriptor and unmounts the
share before the manager stops QEMU.

Set `ARCH` and `ACCEL` for the selected guest, `FIRMWARE_DIR` to the QEMU EFI
directory, `KERNEL` to its built Vinix ELF, and `KERNEL_SHA256` to the verified
digest. Use a short, fresh `VM_QUALIFY` output path for the private VM state.

```sh
v -enable-globals -cc cc run tools/development/qualify-vinix-share.v \
  "$ARCH" "$ACCEL" "$FIRMWARE_DIR" "$KERNEL" "$KERNEL_SHA256" "$VM_QUALIFY"
```

The runner verifies the kernel embedded in the fixture ISO, the serial
verdict, the host file's identity and contents, and the manager exit status.
It retains the VM configuration, serial log and qualification receipt.

On 2 December 2026, source `6539bb114` passed in macOS-hosted QEMU 11.1.3
with ARM64 HVF and x86-64 TCG. The ARM64 guest used legacy virtio MMIO and
the x86-64 guest used transitional PCI. All seven VM manager test files and
the production 9p protocol and transport host suite passed. The fixture
images, VM state, source pin, tool versions and logs are retained under
`/Users/alex/.local/state/vinix/managed-9p.sBWx5p`. All 94 files matched
`SHA256SUMS`, whose SHA-256 is
`e916f314a1d7694d1bad844e35f4a1656fd250448278f3d36fe8e1aa39074cd9`.
