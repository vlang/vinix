# Reconnect to a live IPv4 trial over OpenSSH

The host runner starts a disposable QEMU guest with the packaged OpenSSH
server and the Vinix account tools. Two QEMU user-network forwards listen
on host loopback and target the guest's original and trial IPv4 addresses.
The host pins the disposable guest's Ed25519 key before it connects.
Each command opens a fresh SSH connection and the fixture checks the
login UID, the destination reported by `SSH_CONNECTION`, and the active
network profile.

The fixture applies a new address through an authenticated administrator
action and reconnects at the new address. It checks that a direct JSON status
request requires administrator authorization, then retrieves the fingerprint
and remaining time through the authorized JSON command. It confirms with the
recovered fingerprint. A separate trial in the opposite direction expires.
After reconnecting to the restored address, the fixture checks the exact
inactive JSON response. The guest independently checks that the authorization
audit attributed two trials, two JSON status reads and one confirmation to
the login UID. The guest verifies separate `ipv4_trial_confirmed` and
`ipv4_trial_expired` journal records with zero PID and detail, as well as the
supervisor wait statuses.

```sh
v -cc clang -path '@vlib|@vmodules|.|tests/hardware-platform' \
    run tests/network/ipv4-trial-ssh/run.v \
    aarch64 KERNEL PACKAGED_SSH_ROOT TRIAL_ELF_BUILD NEW_STATE_DIR \
    30714 30715
```

Use matching architecture inputs and two distinct unused loopback ports.
`PACKAGED_SSH_ROOT` is a staged root containing the packaged BusyBox,
OpenSSH server with PAM, account files, and its shared libraries.
`TRIAL_ELF_BUILD` is the `guest` build directory from a current account trial
run. It supplies the admin, account, auth, auth daemon, and system executables
from the retained `program-N` build directories.
[Account trial fixture](../../../docs/managed-ipv4.md#live-static-ipv4-trial-qualification)

The fixture uses its own accounts and keys inside the disposable VM.
Both network forwards are confined to host loopback. The controller and
guests use the same physical host.

## Qualification

On December 2, 2026, runner `c30f064b6` passed on AArch64 HVF and x86-64
TCG. It used the `e4fb8cbfc` kernels from the live profile qualification,
the `b23c79eac` account trial executables, the packaged PAM-enabled server
from the fleet directory qualification, and the host OpenSSH 10.5p1
client. [Fleet directory qualification](../../../docs/remote-organization.md)

Both changes closed the initiating SSH connection. Fresh pinned
connections authenticated as UID 1000 at `10.0.2.6` and `10.0.2.22` as each
address became active. The client confirmed the first trial at `10.0.2.22`.
It regained that address after the watchdog restored it on timeout of the
second trial. Both guests audited two starts and one confirmation by the
login UID and recorded the two watchdog outcomes.

The source patch, staged executables, kernel digests, QEMU arguments, SSH
transcripts and guest logs are at
`~/.local/state/vinix/section18-ipv4-ssh.7JKaNv`. The successful runs are in
`arm-final` and `x86-final`. The complete retained workspace passed typed
inventory read-back. The adjacent `section18-ipv4-ssh.7JKaNv.inventory.json`
has SHA-256 `f1056b24ee3b35dd74c94e9d0ac86d0fb6a4fcc9c2d39c91576e754b1332d530`.

The JSON status fixture also passed on both guest architectures using
fresh production-staged account tools. [JSON status qualification](../../../docs/managed-ipv4.md#ipv4-trial-json-status-qualification)
