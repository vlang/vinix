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
