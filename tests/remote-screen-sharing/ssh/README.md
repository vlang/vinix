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

The check uses a built Vinix desktop and an account services root with
`vinix-session`, `vinix-authd` and `vinix-system` under `usr/sbin`. It starts
the normal session manager and drives a local QEMU keyboard and tablet at
1024 × 768. The runner signs in at the greeter, invites an SSH viewer from
Capture, and clicks **Share screen**. The RFB viewer checks for silence
before approval and reads a nonblank composed desktop rectangle. After
**Super+L**, the viewer sees EOF, the guest checks that the seat is inactive
and the invitation is gone, and the runner verifies the greeter has painted.
The check uses disposable credentials with the account suite's scrypt work
factor. View-only access is the default with the viewer inside the guest.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform|tools' run tests/remote-screen-sharing/ssh/graphical.v \
  aarch64 /path/to/vinix-kernel /path/to/staged-root /path/to/account-services \
  /path/to/vinix-desktop /path/to/new-state-dir
```

Pass `x86_64` and matching native inputs for a UEFI guest with VGA and USB
input devices. The architecture argument defaults to `aarch64`.

### Third-party client outside the guest

Append the path to LibVNCClient's `ppmtest` executable to run the viewer and
SSH client on the QEMU host. Build the upstream `client_examples_ppmtest`
CMake target. The runner uses its standard endpoint and raw encoding options,
and reads the `framebuffer.ppm` written by the example client.
[Upstream LibVNCClient example](https://github.com/LibVNC/libvncserver/blob/LibVNCServer-0.9.15/examples/client/ppmtest.c)

```sh
v -path '@vlib|@vmodules|tests/hardware-platform|tools' run tests/remote-screen-sharing/ssh/graphical.v \
  aarch64 /path/to/vinix-kernel /path/to/staged-root /path/to/account-services \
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

### One-shot viewer audio

Use `--audio` to run the audio check with the runner's built-in RFB client.
It needs host curl and a desktop build with viewer audio. The runner uses
VirtIO sound on AArch64 and Intel HDA on x86-64.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform|tools' run tests/remote-screen-sharing/ssh/graphical.v \
  x86_64 /path/to/vinix-kernel /path/to/staged-root /path/to/account-services \
  /path/to/vinix-desktop /path/to/new-state-dir --audio
```

The outside viewer stays connected in view-only mode. Host curl uploads
stereo PCM through Unix-to-Unix SSH forwards to the active desktop UID’s
audio socket. The runner checks refusal before any audio consent and denial
for a different authenticated UID while consent is active. A local tablet
click grants one upload. The owner receives HTTP 204 after playback, and
another upload requires a fresh click. The second approved clip has distinct
tones in its prefix and tail. The runner observes the prefix in QEMU's
live recording before pressing Super+L. Lock closes the upload without a
successful HTTP response, closes the picture, and returns to the greeter
while SSH stays connected. The final recording must contain the first
clip's tone, only part of the second clip's prefix, and zero frames of
its tail or the denied tone.

The guest also checks that the desktop wrote exactly one private playback
completion event, with fixed fields and zero numeric detail. The clip that
lock interrupted contributes no completion.

### One-shot incoming file

Use `--file` with host curl and a desktop build that supports incoming files.
The built-in outside viewer stays connected in view-only mode. The runner
checks that the upload socket refuses a request before local consent, then
clicks **Receive a file** in the sharing tray. A second authenticated SSH
account still receives a permission error. The desktop account can send one
binary payload through its Unix-to-Unix forward and receives HTTP 204.
A replay needs fresh local consent.

The guest checks that the destination is still absent. The runner opens
**Save received file**, enters a filename already in use, and then enters
a new name. The guest verifies that the existing file retains its contents
and the new file contains the exact uploaded bytes and has mode `0600` and
the desktop account’s UID. The runner grants a second upload and locks with
that file awaiting a save. The receiver socket stays closed, the local files
retain their contents, and the viewer sees EOF while the SSH transports
remain connected. The greeter paints again.

The SSH fixtures opt the test accounts into `AllowStreamLocalForwarding local`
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

On 2026-12-02, graphical audio passed on AArch64 QEMU HVF from source
revision `6bbeeecf69144385423d98c9a8ca3c0f85988e65` with the fixture changes
recorded in the archive. The authenticated owner received HTTP 204, and
packaged OpenSSH denied a second authenticated account with `EACCES` while
the socket was armed. The owner’s attempts before consent, after playback
and after local lock failed because the audio socket was absent. The VirtIO
recording contained all 12,000 approved frames at 48 kHz stereo and zero
denied frames. The RFB viewer saw EOF after local lock, both audio SSH
connections remained up, and the greeter painted. The separate LibVNCClient
and in-guest graphical checks also passed. The macOS clients and Vinix VM
ran on one physical machine.

The complete audio boot workspace, source patch, input digests,
executables, recording and graphical regression logs are in
`~/.local/state/vinix/section18-ssh-audio-graphical/ssh-audio-proof.tar.zst`.
The archive and a full restoration passed byte, path, type, mode and link
checks. Archive SHA-256
`b7f78f687391b668c1f2b260128ae1651e8b42bfde16c98e07bd884b14f7d9c3`.

### x86-64 graphical audio qualification

On 2026-12-02, fixture revision `02500c57a` passed on x86-64 QEMU TCG
through UEFI. It used the native compositor and account services built from
`71ecfec47`, the retained kernel from `c69c7fb04`, packaged OpenSSH 9.9p2,
e1000 networking, VGA, USB input and Intel HDA. The desktop and the outside
clients ran on the same physical host.

The owner received HTTP 204 after local approval. The other authenticated
UID received `EACCES` while the socket was armed. The owner was refused
before consent, on replay and after lock. The Intel HDA recording contained
all 12,000 approved frames at 48 kHz stereo and zero denied frames. The
viewer received a nonblank desktop region after approval, saw EOF at lock,
and the SSH tunnels stayed connected. The greeter painted again. The
AArch64 audio and in-guest viewer regressions and the native waveform checks
also passed.

The complete x86-64 boot workspace, desktop build inputs, source patch,
screenshots, waveform and AArch64 regression records are archived at
`~/.local/state/vinix/section18-ssh-audio-graphical-x86/x86-graphical-ssh-audio.tar.zst`.
The decoded archive matched the original paths, bytes, types, modes and
link targets. Archive SHA-256
`fccb50524c2c55522f60605aa0fd75b4a6c3974eb824b9785df64e30ae6f3ef2`.

### Graphical incoming file qualification

On 2026-12-02, the incoming-file workflow passed on AArch64 QEMU HVF and
x86-64 QEMU TCG. Both used the controller from source base
`e165664bc6dfa120a6d3fc91640b755dd847a611` with the archived fixture patch.
The guests used the previously qualified AArch64 desktop from `6bbeeecf6`,
the x86-64 desktop from `71ecfec47`, and kernels from `c69c7fb04`. The
OpenSSH clients and QEMU ran on one physical host.

The host received two HTTP 204 responses from each guest for separately
approved uploads. The local picker displayed its occupied-name refusal,
preserved the original file, and saved the first payload under a new
owner-only filename. The second payload reached the **File ready to save**
state before the local lock closed the share. The AArch64 graphical audio
and in-guest viewer regressions also passed.

The complete boot workspaces, input binaries and digests, fixture patch,
serial logs, SSH logs and screenshots are in
`~/.local/state/vinix/section18-ssh-file-graphical/graphical-ssh-file.tar.zst`.
The decoded archive matched all original paths, bytes, types, modes and
link targets. Archive SHA-256
`7d625015a144280ade9c123271ea1cbfa33f9cb3e7f8fa08d39bb30e145b7c6e`.

### In-flight audio revocation qualification

On 2026-12-02, fixture revision `5d35a1e99` passed on AArch64 QEMU HVF with
VirtIO sound and x86-64 QEMU TCG with Intel HDA. It reused the retained
production desktops from `6bbeeecf6` and `71ecfec47`, their qualified boot
inputs, and packaged OpenSSH. The QEMU guests and outside clients ran on
the same physical machine.

Each first clip played all 12,000 frames and returned HTTP 204. The runner
observed frames from the second approved clip before pressing Super+L.
The final recordings retained 5,191 and 6,037 frames of that clip,
respectively, with zero frames of its distinct tail or the denied tone.
The curl upload reached EOF without HTTP success, RFB disconnected,
and the authenticated SSH forwards stayed open.

Each direct guest fixture also disconnected the upload sender during
playback, re-armed audio and played a complete new clip. The waveform
checker counted 1,024 canceled frames on AArch64 and 452 on x86-64.
The native remote sharing module tests passed with manual memory management.

The full boot workspaces, source patch, input digests, waveforms and device
checks are in `~/.local/state/vinix/section18-active-audio/active-audio.tar.zst`.
The decoded archive matched the retained paths, bytes, modes, types and
link targets. Its SHA-256 is
`7240a7bbe9ebe3b710da317e27fad7739dd45925c3643549e90ad013ff71af8b`.
