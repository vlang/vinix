# Screen sharing through packaged OpenSSH

Use a fresh state directory and a staged Vinix root containing BusyBox, the
architecture's packaged OpenSSH client and PAM server, curl, and the native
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

After control is revoked, the local controller offers one file. The fixture
checks that the other SSH account cannot consume the offer and that the
session owner receives the exact binary contents with curl through an
OpenSSH Unix-to-Unix local forward. It also checks that the guest socket
disappears after the one-shot download.

The local controller then enables a separate one-shot upload socket. The
other SSH account receives a permission error. The owner uploads binary data
with curl through a Unix-to-Unix forward. The test checks that the original
file stays intact, the new file appears only after a separate local save,
and the new file contains the exact bytes the owner sent.

The production RFB server runs under the owner's UID. This fixture supplies
a deterministic framebuffer and drives consent, control revocation and stop
from the guest test controller.

## Graphical consent and lock

The AArch64 check uses a built Vinix desktop and an account services root with
`vinix-session`, `vinix-authd` and `vinix-system` under `usr/sbin`. It starts
the normal session manager and drives a local QEMU keyboard and tablet at
1024 × 768. The runner signs in at the greeter, invites an SSH viewer from
Capture, and clicks **Share screen**. The RFB viewer checks for silence
before approval and reads a nonblank composed desktop rectangle. After
**Super+L**, the viewer sees EOF, the guest checks that the seat is inactive
and the invitation is gone, and the runner verifies the greeter has painted.
The check uses view-only access with the viewer inside the guest.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform|tools' run tests/remote-screen-sharing/ssh/graphical.v \
  /path/to/vinix-kernel /path/to/staged-root /path/to/account-services \
  /path/to/vinix-desktop /path/to/new-state-dir
```

### Third-party client outside the guest

Append the path to LibVNCClient's `ppmtest` executable to run the viewer and
SSH client on the QEMU host. Build the upstream `client_examples_ppmtest`
CMake target. The runner uses its standard endpoint and raw encoding options,
and reads the `framebuffer.ppm` written by the example client.
[Upstream LibVNCClient example](https://github.com/LibVNC/libvncserver/blob/LibVNCServer-0.9.15/examples/client/ppmtest.c)

```sh
v -path '@vlib|@vmodules|tests/hardware-platform|tools' run tests/remote-screen-sharing/ssh/graphical.v \
  /path/to/vinix-kernel /path/to/staged-root /path/to/account-services \
  /path/to/vinix-desktop /path/to/new-state-dir /path/to/ppmtest
```

QEMU forwards a host loopback port to its guest's packaged SSH listener.
The host SSH client pins the disposable guest key, authenticates with an
ordinary account and forwards a second loopback port to the compositor's Unix
socket. The runner verifies that the connected viewer has yet to negotiate
RFB or write a picture before the local approval click. After approval it
compares the captured frame to the corresponding local QEMU frame. The
viewer reports EOF after the local lock while the SSH connection is still
alive. The runner also checks that the guest removed the seat and invitation
and painted the greeter again.

Both fixtures opt the test accounts into `AllowStreamLocalForwarding local`
and `AllowTcpForwarding local`. The latter also permits client-initiated TCP
forwarding for those accounts. In the packaged OpenSSH version, disabling
local TCP forwarding or setting `PermitOpen none` blocks the Unix channel
too. [OpenSSH 9.9p2 session permissions](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/session.c#L332-L345), [OpenSSH 9.9p2 Unix channel permissions](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/channels.c#L4604-L4639)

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

The AArch64 graphical check also passed on 2026-12-01. It used test base
revision `c717b1d025e9781897773e9414f062e0e3f148a6` with the fixture here,
and a retained compositor from `f2cfd1d2e676c85ded3e6ef26453300dc1673d1f`
with SHA-256 `cab0e801ad1e313ee37779f64715fc5aa8c1a65488ffbe9cb512b6af600b6cb6`.
The compositor predates the clipboard changes. The boot inputs, exact
executables, screenshots from invitation through locked greeter, guest C,
and serial log are under `~/.local/state/vinix/s18-live-gui-final`. The
verified `s18-live-gui-final.inventory.json` receipt has SHA-256
`6e26f4a330e63e0aee09390e61592de5d87e10c01e881322d9fe424aeb27ce5e`.

The file-offer fixture passed on AArch64 and x86-64 QEMU with file sharing
from `b1ccf6138` and the controller in this revision. The guest serial logs
record `Permission denied` for the other UID at the file socket. The owner
received the exact selected bytes and the socket closed after one request.
This replay used a fixture framebuffer and local consent controller.

The complete compressed boot workspaces, per-architecture inventories,
serial logs, source patch and input digests are under
`~/.local/state/vinix/section18-file-ssh.P5ycLl`. Its verified sibling
`.inventory.json` receipt has SHA-256
`bf74e30c3a6897aa39e3848239d1a57a0e84ca4a1a66b71e83fa07eebed2b3db`.

Both AArch64 and x86-64 QEMU passed the inbound-file checks on 2026-12-01
with `e4621ea3cdd40cb7f1305938969c3506b5e6ce55`. The guests used packaged
OpenSSH, PAM and curl over loopback. The fixture supplied the framebuffer
and local approval actions. The native sharing module and headless desktop
checks also passed, including disconnect with queued viewer data, local
selection of the destination and display-off cleanup.

The complete compressed guest workspaces, input digests, source revision,
archive checks and host test logs are under
`~/.local/state/vinix/section18-inbound-share-final`. The verified sibling
`.inventory.json` receipt has SHA-256
`560bd7d570f99a26f8e9dff63276f29cfda0ab721096230d616bded8cf9ea075`.

The host-viewer check and the original guest-viewer check both passed on
AArch64 QEMU HVF on 2026-12-01 with fixture revision `0644d7b90` and a
fresh compositor built from `640d61ccd`. The unmodified LibVNCClient 0.9.15
example negotiated RFB 3.8 from the macOS host. All 307,200 pixels in its
640 × 480 capture matched the downsampled QEMU frame. Local Super+L
returned to the greeter and closed the RFB channel while SSH stayed
connected. The host and Vinix guest ran on the same physical machine.

The complete boot workspaces, source patch, compiled viewer, viewer source
archive, compositor build inputs and recordings are under
`~/.local/state/vinix/section18-third-party-viewer`. Both compressed
workspaces were verified against their original byte and file metadata
inventories. The verified sibling `.inventory.json` receipt has SHA-256
`afe2295fd8161ca4de5cee333373c04feeca83cad854e78820056ed0d0037b41`.
