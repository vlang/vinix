# Nested Alpine on disk-installed Vinix

The AArch64 gate runs `vinix-vm` as UID/GID 1000 on a Vinix system
installed to a disposable GPT disk. QEMU uses HVF for the outer Vinix
guest on Apple silicon and TCG for the Alpine guest inside Vinix.
Both guests run with external networking disabled.

## Replay

Supply the [partition installer ISO](../iso-partition-install/README.md)
and the successful
[initramfs-hosted Alpine installer fixture ISO](../../tools/development/virtual-machines.md#vinix-hosted-aarch64-installer)
with their SHA-256s. The nested fixture ISO supplies its exact root
archive, signed Alpine package overlay and OpenSSL addition. Stage the
current native VM manager and supply its recorded SHA-256. Keep the state
directory new and on a filesystem that supports sparse files.

```sh
build-support/source-tools/run install-qmp /path/to/vinix-qmp
v -gc none -cc cc run tools/development/stage.v aarch64 /path/to/development
v -cc cc -path '@vlib|@vmodules|.' run \
  tools/development/vmfixture/installed-host.v \
  BASE_INSTALLER_ISO BASE_SHA256 NESTED_FIXTURE_ISO NESTED_SHA256 \
  /path/to/development/usr/bin/vinix-vm MANAGER_SHA256 \
  /path/to/vinix-qmp /path/to/new-state
```

The controller uses QEMU, `qemu-img`, `sgdisk`, `xorriso`, `bsdtar`,
`dd`, `debugfs` and the AArch64 musl cross compiler. Set `VINIX_DEBUGFS`,
`VINIX_QEMU_IMG` or `CC_AARCH64` for tools outside the normal search
path. The partition gate checks both GPT copies and unrelated data.
The installed-host fixture gives each outer disk-only boot 2,400 seconds
to cover the nested TCG boots and the disk installation.

The outer installer first refuses an occupied partition. After a successful
install, the fixture boots Vinix with the installer detached. The guest
confirms that the emulator, manager, installer and package index are on the
installed VJFS root. It checks that an ordinary account's unapproved JIT
request is denied, then authorizes JIT on a read-only emulator bind mount.

The ordinary account provisions the managed 2 GiB qcow2, installs Alpine
from the signed packages on a read-only 9p share, detaches the optical
media and boots the inner disk. Alpine observes a writable ext4 root and
writes a receipt. The second cold boot of Vinix repeats the JIT policy
check, starts the same managed disk and verifies the Alpine receipt.

After Vinix shuts down, the controller uses a scratch copy of its VJFS
partition to extract the three nested serial logs and the exact qcow2.
It checks the saved install, disk boot and persistence markers and runs
`qemu-img check` on the extracted disk.

### Optional guest networking and guest agent

Append `--guest-integration APK_REPO REPO_SHA256 SSH_ROOT SSH_ROOT_SHA256`
to the replay command. `APK_REPO` is the `--guest aarch64` output of
[`native-repository.v`](../../tools/development/vmfixture/native-repository.v).
The staged `SSH_ROOT` contains `usr/bin/ssh` and `usr/lib/libcrypto.so.3`
from the [AArch64 network-tools layer](../../scripts/build-network-tools-aarch64.sh).
Use `vinix-build hash` on each tree to obtain its pin. The controller
generates fresh fixture keys and pins the guest's public key in the
installed Vinix client configuration.

After verifying the existing persistence receipt on the second outer
disk boot, the ordinary Vinix account starts Alpine again from its qcow2.
The outer QEMU still has no network adapter. Inside Vinix, the VM manager
enables QEMU user networking with the SSH forward on `127.0.0.1:2222`
and the private guest-agent socket. Alpine installs the signed OpenSSH
and guest-agent packages from the read-only 9p share and obtains its
address through QEMU DHCP. The fixture checks the live forwarding socket
in `/proc/net/tcp`, exercises SSH with and without the test key and
validates the four guest-agent replies. The guest agent enables the four
read-only queries plus the synchronization command. Host readback of the
stopped VJFS partition verifies the saved replies and SSH evidence and
checks the qcow2 again.

The networking boot gives Alpine up to 1,200 seconds to reach its serial
login prompt. A stopped disk with the original persistence record can
retry that stage on its next boot. The controller's
`--readback STOPPED_STATE --guest-integration` mode repeats the disk
readback without starting either VM. The state must contain the stopped
`vm/target.img`, `vm/disk-build.log` and `vm/disk-verify.log` and must have
room for a scratch partition and a new `evidence/` directory.

## Provisioning controls

The original manager reached the installed Vinix root and passed the
ordinary-account JIT denial. After 900 seconds its VM directory held both
64 MiB firmware files and 172,108,800 bytes of the 288,890,880-byte
installer ISO. The manager had yet to create the config or qcow2. The
host confirmed these observations with read-only inode inspection on a
scratch copy of the stopped VJFS partition.

The manager in `8b0489909` provisioned the same private VM in 98 seconds,
including verification of the stored input digests. This replay reached
Alpine's OpenRC hardware-driver stage by the original 180-second login
limit. The installed-host fixture now allows 480 seconds for the login
prompt.

## Qualification on 2 December 2026

The final replay provisioned the VM in 61 seconds under QEMU 11.1.3 HVF.
The Vinix installer refused the occupied target and preserved both GPT
copies and the unrelated partition. Both later Vinix processes booted
with only the installed disk. On each boot the root mount, the installed
input device and UID/GID 1000 checks passed.

Alpine 3.22.2 ran under native QEMU 9.1.2 TCG. Its installer consumed the
signed 9p package repository and shut down after installing to the qcow2.
Alpine then booted twice with the installer medium removed. The second
boot also followed a cold boot of the outer Vinix host and read the
receipt from the first Alpine disk boot. Native and host `qemu-img check`
passed. The live Alpine installer reported a RAM-root remount warning
while powering off.

The base installer was qualified from Vinix source `dd52d6868`. The
outer kernel read back from the installed EFI partition matched the
kernel extracted from both outer ISOs. The manager was built from
`b39c2b0b9` with the exact copy change in `8b0489909`.

| Artifact | SHA-256 |
| --- | --- |
| Base installer ISO | `d9c56abd4c0b6a36ba944233223503545378a974cd88bc924275cb245e05964b` |
| Native nested fixture source ISO | `f5d483152d4774cdddedb843ce0394a52481174ce40c6da87e752748f24d9131` |
| Final outer installer fixture ISO | `057caddd00114a50e8a368fe8bf63ed53e71226c0b3f5fe184b32bc1d33e05f0` |
| Installed outer kernel ELF | `b1b354b2f3a68b51ac5d67bc9ffbbe804c5d2969ea7e4f9ae07b765cce439a35` |
| Installed native manager | `cdcc5f83240edbf1a55eefc22a62a31c78ad10c3ae631dc25122a83f4981fce6` |
| Alpine qcow2 read back from VJFS | `62698a5938a28ae7b7c644bcd77156a7a998f9ce3438a1a5b3535a62ceec7aaf` |

The inputs, original Vinix disks, both controls and final readback are
retained in `/Users/alex/.local/state/vinix/s17-installed-vm-20261202`.
The passing workspace is `c`. Its typed inventory `c.inventory.json` has
SHA-256 `3af1d49c88a7c0d03907fda8d7d54402d5264313dc024cb69c2e020dccec757f`.
The `SHA256SUMS` manifest verified all 74 entries and has SHA-256
`02d4872ad7bacf22e3e9f6d8153b18f3de64dcef2126ad498ff81eefd391fbc8`.
`outer-disks.sha256` records the original byte digests of all three outer
disks. The seven VM core host test files also passed with the buffered
manager in an isolated checkout.

## Guest integration on 2 December 2026

The `6976858ae` fixture passed on disk-installed ARM64 Vinix as
UID/GID 1000. Native QEMU 9.1.2 TCG booted Alpine 3.22.2 from the
managed qcow2. Alpine installed OpenSSH `10.0_p1-r11` and QEMU guest
agent `10.0.0-r1` from the signed, read-only 9p repository. QEMU DHCP
assigned `10.0.2.15`. The manager obtained all four guest-agent replies
and verified that the guest enabled those queries and the synchronization
command. Vinix exposed one TCP listener on `127.0.0.1:2222`. OpenSSH
refused the connection without a key, then accepted the pinned test key
and returned `vinix-guest-share` as the ordinary Alpine account.

The 480-second control reached OpenRC's login-record stage before timing
out. A retry reached login and found Alpine's installer share already
mounted by `fstab`. The fixture now allows up to 1,200 seconds for the
networking boot and releases the existing mount before mounting the
integration share. A further control verified guest-agent replies and
the no-key refusal. The fixture now preserves the expected exit status
from that refusal so it can continue with the keyed check.

The passing retry cold-booted a private copy of the original installed
Vinix disk with the final fixture `/sbin/init`. The host verified the
updated ELF by byte comparison and checked both GPT copies. Vinix and
Alpine shut down cleanly. Independent VJFS readback verified the agent
JSON, listener row, both SSH results and nested serial log. Native and
host `qemu-img check` passed. The extracted qcow2 SHA-256 is
`a5251fb74a67be3a1e48d60ac55e36457113e59a4fc6edc224ed42e9f23cc954`.
The macOS-hosted integration controls also passed on AArch64 and x86-64,
and all seven VM core host test files passed.

The transcripts, input pins, readbacks and exact disk reconstruction
deltas are retained under
`/Users/alex/.local/state/vinix/s17-installed-vm-net-20261202`.
The compact bundle includes replay instructions. Its 148-entry
`SHA256SUMS` verified with SHA-256
`a77022419764590c0efc4f80539a38bf785122fc1ea7f120123f97904337b6ad`.

## x86-64 installed VM media check

The x86-64 fixture runs Alpine's live system from a read-only virtual CD-ROM.
It writes a test marker to the private 64 MiB qcow2 and reads it after a cold
boot of the Vinix host. The native `qemu-img` checks the qcow2 after each
Alpine shutdown. The controller extracts it from the stopped VJFS partition,
checks it again with the host tool and verifies the marker bytes independently.
The initial installer refusal and both GPT checks use the same partition runner
as the ARM64 fixture.

Supply the verified Alpine x86-64 APK closure for `qemu-system-x86_64` and
`qemu-img`. The stager checks the dependency tree pin and the Alpine Virt
ISO and OVMF pins. It sets the serial console in the live ISO's GRUB
configuration and records the transformed ISO digest in the VM config.
Both the Vinix host and its nested VM run offline under TCG.

Alpine ships x86-64 TCG as a loadable module. The stager puts the module
and QEMU's firmware data under the emulator's relocated `qemu-bundle`.
The bundle follows QEMU's [module and data path lookup](https://github.com/qemu/qemu/blob/v9.1.2/util/cutils.c#L1093).

```sh
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development' run \
  tools/development/vmfixture/installed-x86-stage.v \
  VERIFIED_APKS APK_TREE_SHA256 ALPINE_VIRT_ISO ISO_SHA256 \
  OVMF_CODE CODE_SHA256 OVMF_VARS VARS_SHA256 NEW_STAGE_DIR
v -gc none -cc cc run tools/development/stage.v x86_64 /path/to/development
v -cc cc -path '@vlib|@vmodules|.' run \
  tools/development/vmfixture/installed-host.v --x86-media \
  BASE_INSTALLER_ISO BASE_SHA256 NEW_STAGE_DIR/rootfs ROOT_SHA256 \
  /path/to/development/usr/bin/vinix-vm MANAGER_SHA256 \
  /path/to/vinix-qmp /path/to/new-state
```

The stager prints the root tree digest for `ROOT_SHA256`. The Vinix fixture
checks the installed QEMU and media paths belong to the VJFS root and to root.
It confirms that the ordinary account's unapproved JIT exec is refused and
that the fixture's administrator-approved read-only QEMU mount permits
launching the pinned emulator. The manager creates and starts the VM as
UID/GID 1000 without changing this mount policy. The fixture allows up to
1,200 seconds for each nested boot's serial login prompt. Append
`--early-console` to the stager command to enable Linux UART early output
and remove `quiet` from the kernel command line. Add `--debug-init`
after `--early-console` to trace Alpine's boot-media discovery, including
the `nlplug-findfs` device scan. [Alpine mkinitfs 3.12.0](https://github.com/alpinelinux/mkinitfs/blob/3.12.0/initramfs-init.in#L762-L774)

Use `--readback STOPPED_STATE --x86-media` for a separate host readback
after both media markers have been recorded and the Vinix host has shut
down. Set `CC_X86_64`, `VINIX_DEBUGFS` or `VINIX_QEMU_IMG` when the
corresponding tool lives outside `PATH`.

Use `--x86-media --extended-login` for a replay with up to 1,800 seconds
for each nested login. The outer 2,400-second allowance covers VM startup,
the guest checks and shutdown.

### x86-64 native qualification on 2 December 2026

All 49 APKs in the Alpine 3.21 dependency closure passed their RSA
signatures and signed SHA-256 payload checks. The fixture installed Vinix
from the x86-64 partition installer built at `dd52d6868`. The occupied
partition was refused. Vinix then booted from its installed VJFS root and
confirmed the JIT denial for UID/GID 1000 before applying the fixture's
approved read-only mount.

Native `qemu-img` and `qemu-system-x86_64` both reported version 9.1.2,
packaged as `9.1.2-r1`. The ordinary account provisioned the 64 MiB qcow2
in 29 seconds. A control with the module outside the relocated bundle
failed to load TCG. With the bundle, the manager reached QMP readiness.
The inner UEFI selected the VirtIO SCSI CD-ROM and GRUB selected Alpine.
The Alpine GRUB build reported that its serial module was unavailable.
UEFI console redirection still recorded those boot messages.

The baseline nested run did not reach Alpine login within 1,200 seconds.
The fixture sent a successful QMP quit and QEMU recorded exit code zero.
Host readback from the stopped Vinix disk matched the staged binaries,
TCG module and optical ISO byte for byte. The extracted 64 MiB qcow2
passed `qemu-img check`. Its marker sector was still zeroed. The baseline
did not reach the second Vinix boot.

A direct macOS QEMU 11.1.3 control with the final ISO and the same
machine settings also reached GRUB and timed out awaiting serial login.
An earlier direct control booted a separate build of the Alpine ISO,
confirmed the read-only optical mount and wrote the expected sector
marker to its qcow2. Linux login and cold marker persistence on installed
x86-64 Vinix remain open.

| Artifact | SHA-256 |
| --- | --- |
| Base installer ISO | `45e172e160c1f77c2b4a36f33f795fb8c7e6a5d63e6472667ef4a3af8169cc12` |
| Native VM manager | `4518d3f8a9e56dd887c110d3c827bf28be95c8a745e5a3920cd2636bfd2f1269` |
| Native QEMU executable | `24b87793264fce00c0cc38f71e5b36d59780cff9015fe77d0cd4784f550155c5` |
| Native qemu-img | `4a8a870260442b884b4a32fb351f5b7dfaa9fb06efd6743a75e1701065a619c3` |
| Native QEMU TCG module | `f4a80f5437b9fa22c9ea0b6e714732d34f1fecd5c7e4df276d6a2f2835cd8783` |
| Transformed Alpine optical ISO | `b9f1e05e9470473482c51a195ba7311328fc3f127d530f4ede7f66cd03f7035c` |
| qcow2 from the stopped Vinix disk | `1b7af784841125887e688254229e282829e17245d0e47fe7280da9b68a30d9e1` |

The disk, serial logs, package proofs and controls are retained under
`/Users/alex/.local/state/vinix/section17-native-x86-vm.NsJ6ec`.
The 37-entry `native-baseline-SHA256SUMS` verified with SHA-256
`d4d154110efa732b153b34327abb69a5d4d0e9d94928f876784723c1e9b58b35`.
It pins the separately verified package and control manifest
`input-control-SHA256SUMS`.

#### Early-console replay

A second fresh installation used the same signed QEMU binaries and the
Alpine media staged with `--early-console`. The ordinary account provisioned
the qcow2 in 57 seconds and reached QMP readiness. Linux 6.12.51-0-virt
enabled its UART boot console and ran `/init`. Alpine Init 3.12.0-r0 found
the 64 MiB VirtIO disk at `/dev/vda` and the VirtIO SCSI CD-ROM at
`/dev/sr0`. It finished loading boot drivers and reached
`Mounting boot media...` at kernel time 626.798003 seconds.

The serial transcript was unchanged in the 17-minute, 19-minute and
final readbacks. The 1,200-second login bound expired and the fixture
sent a successful QMP quit. QEMU recorded exit code zero. The stopped
Vinix disk readback matched the staged ISO and native QEMU inputs byte
for byte. The extracted qcow2 was byte-identical to the baseline qcow2,
passed host `qemu-img check` and had a zeroed marker sector. The completed
media mount, Alpine login and cold marker persistence remain open.

| Early-console artifact | SHA-256 |
| --- | --- |
| Transformed Alpine optical ISO | `f69efe034080355da9e4c6bb859406daab7f5dcc7ae8f00cb7c21eeda2480cd7` |
| Nested serial transcript | `7a0f5e81e6041b3c8a675283f2f4043a3cf0bd8d29dce4752affe3acae83504c` |

The 48-entry `native-early-console-SHA256SUMS` in the same state
directory verified with SHA-256
`c3547dbd380636886a944c99e9dc9d66af81828dff336cb981845448ba2b6d27`.
It includes the serial snapshots, stopped disk and readback. All seven
VM core host test files passed. The ARM64 fixture cross-compiled and
read back its earlier stopped VJFS disk. The x86-64 host readback
rejected the incomplete baseline because its first nested media receipt
was missing.

#### Direct optical controls

Five direct macOS QEMU 11.1.3 TCG controls used the manager's x86-64
Q35 machine settings, OVMF inputs and VirtIO disk. Each waited for
the login prompt in the serial log before connecting. The original,
baseline and early-console ISOs passed with VirtIO SCSI. The
`--early-console --debug-init` ISO passed first with the same VirtIO
SCSI device and then with a SATA CD-ROM. Both diagnostic controls
recorded the device scan and completed Alpine's boot-media mount.
All five verified the read-only optical mount and wrote a marker
independently read from the checked qcow2.

The 65-entry `direct-optical-SHA256SUMS` in the same state directory
verified with SHA-256
`a0ab51b35d974c56bf27ea00edb89487ce317fbb7c9cc29b1d68dfee2ce53804`.

#### Native optical discovery

The same VirtIO-SCSI diagnostic ISO booted on installed x86-64 Vinix.
`nlplug-findfs` identified `/dev/sr0` as ISO 9660, mounted it and added
its APK repository. Alpine finished mounting the media at kernel time
558.348216 seconds and installed all 28 packages for the live root
without networking. It switched to the new root and started OpenRC
0.62.6. OpenRC had mounted `/dev/mqueue` when the serial login deadline
expired. The fixture sent QMP quit and native QEMU exited with code zero.

Host readback of the stopped VJFS disk matched the staged optical image
and native QEMU inputs byte for byte. Its qcow2 passed `qemu-img check`
and the test-marker sector was zeroed. The diagnostic ISO SHA-256 is
`238e4d7b78d200f791e2b61633978679758b72c2388f503e8f89cdc29be3a2c3`.
The stopped nested serial SHA-256 is
`cbfe93c73094aa3391fc165b76029da42f668fd9b95ee319a9478eaaf04b6e32`.

The 41-entry `native-discovery-SHA256SUMS` in the same state directory
verified with SHA-256
`22b86b355f849f951d71a07cbfeff6f6f90135978dcfa59d6dadae81b850b641`.
It includes the stopped disk, nested transcript and the media comparison.
