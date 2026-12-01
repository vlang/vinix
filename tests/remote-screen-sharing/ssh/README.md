# Screen sharing through packaged OpenSSH

Use a fresh state directory and a staged Vinix root containing BusyBox, the
architecture's packaged OpenSSH client and PAM server, and the native
`vinix-account` and `vinix-auth` tools. The runner uses the hardware-platform
suite's cross-compiler and QEMU configuration. It copies the input root before
starting the fixture.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/remote-screen-sharing/ssh/run.v \
  aarch64 /path/to/vinix-kernel /path/to/staged-root /path/to/new-state-dir
```

Use `x86_64` with the corresponding kernel and staged root for x86-64. The
guest uses loopback for SSH and RFB. It generates disposable host and user
keys and uses the packaged PAM account policy. Two authenticated ordinary
accounts get local forwarding permission. The guest verifies that OpenSSH
reports a filesystem permission error for the second account when it tries
to connect to the desktop owner's Unix socket. For the owner, the test checks
that the viewer receives no RFB bytes until approval, receives an exact
framebuffer, and can send a key event until control is revoked. It verifies
that the viewer can then request another framebuffer and receives EOF when
the share stops.

The production RFB server runs under the owner's UID. This fixture supplies
a deterministic framebuffer and drives consent, control revocation and stop
from the guest test controller. The compositor UI, Super+L, clipboard and a
viewer on a separate machine require their own end-to-end checks.

## Retained results

On 2026-12-01, both QEMU guests passed using repository base revision
`b7a4e80873d09b6a1d030938a2350534a82dec16`, the fixture source here, and a
concurrent working copy of the production sharing module with clipboard
changes in progress. The generated guest C and binaries are retained to
identify the exact tested code. The staged root and kernel inputs came from
`~/.local/state/vinix/s18-ssh.DkIBHK/qualified-arm` and `qualified-x86`.

The workspaces and verified `.inventory.json` receipts are under
`~/.local/state/vinix`.

| Architecture | Workspace | Inventory SHA-256 |
| --- | --- | --- |
| AArch64 | `s18-live-ssh-arm3` | `64adb30710c9861368c8d74dcb0432d1df4502db7cd80509af4d1baee980f8ea` |
| x86-64 | `s18-live-ssh-x863` | `7c00942f09cdaa870c0b157cacca22731b57ba8d373446d89ef177ba7ee39841` |
