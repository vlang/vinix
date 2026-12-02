# Reconnect to a live IPv4 trial over OpenSSH

The host runner starts a disposable QEMU guest with the packaged OpenSSH
server and the Vinix account tools. Two QEMU user-network forwards listen
on host loopback and target the guest's original and trial IPv4 addresses.
The host pins the disposable guest's Ed25519 key before it connects.
Each command opens a fresh SSH connection and the fixture checks the
login UID, the destination reported by `SSH_CONNECTION`, and the active
network profile.

The fixture applies a new address through an authenticated administrator
action, reconnects at the new address, and confirms from there. It then
applies a separate trial in the opposite direction, leaves it unconfirmed,
and logs in again at the prior address after the watchdog records
restoration. The guest independently checks that the authorization audit
attributed two trials and one confirmation to the ordinary login UID.

```sh
v -cc clang -path '@vlib|@vmodules|.|tests/hardware-platform' \
    run tests/network/ipv4-trial-ssh/run.v \
    aarch64 KERNEL PACKAGED_SSH_ROOT TRIAL_ELF_BUILD NEW_STATE_DIR \
    30714 30715
```

Use matching architecture inputs and two distinct unused loopback ports.
`PACKAGED_SSH_ROOT` is a staged root containing the packaged BusyBox,
OpenSSH server with PAM, account files, and its shared libraries.
`TRIAL_ELF_BUILD` is the `guest` build directory from the account trial
qualification. It supplies the admin, account, auth, auth daemon, and
system executables from the retained `program-N` build directories.
[Account trial fixture](../../../docs/managed-ipv4.md#live-static-ipv4-trial-qualification)

The fixture uses its own accounts and keys inside the disposable VM.
Both network forwards are confined to host loopback. The controller and
guests use the same physical host.
