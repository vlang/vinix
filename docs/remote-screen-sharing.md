# Screen sharing

An ordinary graphical login can share its desktop with one viewer at a time.
The compositor uses a private Unix socket. OpenSSH authenticates the remote
login and encrypts the connection to the machine.

1. On Vinix, open the taskbar's **Capture** menu, then choose **Screen sharing**
   and **Invite an SSH viewer**. Capture may be in the hidden icons menu.
2. On the viewer's machine, open an SSH tunnel using the same Vinix account.
   In this example, `1000` is the UID of the graphical account. Run `id -u` on
   Vinix to find that account's UID. Enable local forwarding for the selected
   account with both `AllowTcpForwarding local` and
   `AllowStreamLocalForwarding local` in its `Match User` block. This also
   authorizes client-initiated TCP forwarding for that account on the
   packaged OpenSSH build.
   [OpenSSH server configuration](https://man.openbsd.org/sshd_config#AllowStreamLocalForwarding)

   ```sh
   ssh -N -L 127.0.0.1:5901:/run/user/1000/vinix-session.1000/screen-share user@vinix
   ```

3. Connect an RFB 3.8 viewer to `127.0.0.1` on port `5901`. On Vinix, select
   **Share screen** for view-only access or **Share with control** to give this
   viewer keyboard and pointer access to your open application windows. The
   invitation lasts two minutes. Once a viewer connects, the approval prompt
   expires after 30 seconds.
4. Move the local pointer or press a local key to take control back while
   keeping the viewer connected in view-only mode. To end sharing, select the
   red taskbar badge and choose **Stop sharing**. **Super+L** or **Switch user**
   also ends the share before handing the seat to the password greeter.
   Resuming the session requires its account password and a new invitation.

The share closes when the display blanks, its dimensions change, an application
takes over the physical display, or the desktop exits. It streams the composed
desktop at up to 640 × 480 and five frames per second. The viewer can see the
whole desktop. In control mode they can type, click, scroll, drag, and use
window chrome. Sharing controls, the greeter, the Start menu, and system file
choosers require local input.

## Review sharing activity

Read the session journal from the graphical account to review sharing activity.

```sh
vinix-diagnostics show --session --current-boot --component screen-share
vinix-diagnostics export --session --current-boot --kind screen_share_file_send_cancelled
```

`screen_share_started` marks local approval, before the viewer completes the
RFB handshake. `screen_share_control_granted` records approval with keyboard
and pointer access. `screen_share_control_revoked` marks the return to
view-only access or the end of an approved share that still had control.
`screen_share_stopped` marks the end of an approved share observed by the
compositor, including session lock and viewer disconnect.

The compositor records successful local transfer approvals as separate event
types. Each approval authorizes one send or one incoming transfer.
The panel records an explicit cancellation once when it revokes a pending
transfer. A send gets a completion record after the server writes the full
response to the authenticated file-transfer socket. Saving an incoming file
records success at the destination chosen in the local picker. An audio
completion records that the playback worker drained the clip for a live
grant. The desktop can observe this even if its upload reply is still queued.
An outgoing clipboard record marks the full clipboard payload written to the
viewer socket. An incoming record marks the local **Copy viewer text** action
after the text reaches the session clipboard as sensitive data.

| Event | When recorded |
| --- | --- |
| `screen_share_clipboard_send_approved` | Send clipboard text |
| `screen_share_clipboard_receive_approved` | Allow incoming clipboard text |
| `screen_share_file_send_approved` | Confirm the file picker to offer a file |
| `screen_share_file_receive_approved` | Allow one incoming file |
| `screen_share_audio_receive_approved` | Allow one incoming audio clip |
| `screen_share_clipboard_send_cancelled` | Cancel a pending clipboard send |
| `screen_share_file_send_cancelled` | Cancel a file offer or an in-progress download |
| `screen_share_file_receive_cancelled` | Cancel a pending upload or discard an unsaved incoming file from the sharing panel |
| `screen_share_audio_receive_cancelled` | Cancel a pending or playing audio clip |
| `screen_share_file_send_completed` | Finish writing the response to the file-transfer socket |
| `screen_share_file_receive_saved` | Publish an incoming file at the locally chosen destination |
| `screen_share_audio_playback_completed` | Observe that the active worker drained an approved audio clip |
| `screen_share_clipboard_send_completed` | Finish writing approved text to the RFB viewer socket |
| `screen_share_clipboard_receive_copied` | Install received text after **Copy viewer text** |

Each record uses the fixed component, event type, timestamps, boot identity
and schema version, with both the PID and numeric detail fields set to zero.
Export contains counts by event type. The clipboard records contain no text
or length. Recording is best effort, so the compositor can still revoke
access when the session journal is unavailable.
[Session journals](system-diagnostics.md)

## Clipboard text

Use the red taskbar badge to open the sharing panel during a view-only share.
The local session must allow app clipboard access.

- Copy text on Vinix and select **Send clipboard text** to send it once.
  This action is available for ordinary text in the current clipboard.
  While a send is pending, **Cancel clipboard send** discards the queued text.
  The viewer can continue watching and a separate receive can still complete.
  If a clipboard packet is already partly sent, cancellation closes the viewer
  connection to protect the remaining text.
- Select **Receive viewer text**, then have the viewer copy and send text
  using its clipboard-sharing feature. Select **Copy viewer text** to put the
  received text in the local clipboard, or **Discard viewer text** to clear the
  pending transfer. Copied viewer text is sensitive and excluded from clipboard
  history and later sends.

Viewers that negotiate RFB Extended Clipboard can transfer up to 4 KiB of
plain UTF-8 text, counted after line endings are normalized. An announced viewer
clipboard can be requested when you select **Receive viewer text**. Viewers
using the original RFB clipboard can transfer up to 4 KiB of printable Latin-1.
Both formats accept tabs and line breaks within the limit. Each transfer
expires after 30 seconds. Closing the panel, locking the session, taking back
control, or losing the viewer connection cancels pending text.
[Extended Clipboard specification](https://github.com/rfbproto/rfbproto/blob/master/rfbproto.rst#extended-clipboard-pseudo-encoding) · [Original RFB clipboard message format](https://www.rfc-editor.org/rfc/rfc6143.html#section-7.5.6)

## Send a file

During a view-only share, open the red taskbar badge and select **Offer a
file**. Choose one regular file up to 8 MiB in the local picker and confirm
the offer. Vinix opens that file and accepts one download by the same
ordinary account through a private Unix socket. The peer chooses the
destination filename. A fresh output directory keeps the download separate
from the viewer's existing files.

On the viewer's machine, create a private directory and forward the file
socket in a second terminal. Use the same Vinix UID and account as for the
viewer. Keep the existing viewer connected.

```sh
receive=$(mktemp -d)
echo "$receive"
ssh -N -L "$receive/file.sock:/run/user/1000/vinix-session.1000/screen-share-file" user@vinix
```

After the local user confirms the offer, use the printed directory in
another terminal and choose a filename.

```sh
receive=/path/printed/by/mktemp
curl -q --fail --http1.0 --max-time 60 --remove-on-error --noproxy '*' \
    --unix-socket "$receive/file.sock" --output "$receive/saved-file" http://localhost/file
```

The offer lasts up to 60 seconds. **Cancel file offer**, disconnecting the
viewer, locking, or stopping the share closes both the offer and any
in-progress download. A failed or interrupted attempt requires a fresh local
offer. [OpenSSH local forwarding](https://man.openbsd.org/ssh#L) · [curl download options](https://curl.se/docs/manpage.html#--unix-socket)

## Receive a file

During a view-only share, open the red badge and select **Receive a file**.
The viewer can send one file up to 8 MiB over a second SSH forward to the
upload socket. Keep the viewer connected and use the same account and UID
as the desktop. In the example, the desktop UID is `1000`.

```sh
send=$(mktemp -d)
echo "$send"
ssh -N -L "$send/upload.sock:/run/user/1000/vinix-session.1000/screen-share-upload" user@vinix
```

In another terminal on the viewer's machine, use the printed directory and
the path of the regular file to send.

```sh
send=/path/printed/by/mktemp
curl -q --fail --http1.0 --max-time 60 --noproxy '*' \
    --unix-socket "$send/upload.sock" --header 'Expect:' \
    --data-binary '@/path/to/file' http://localhost/file
```

The upload socket accepts one request within 60 seconds. The file stays in
memory until the local user selects **Save received file**, opens a folder
that only they can write to and enters a new filename. Vinix publishes the
file with owner-only permissions and refuses existing destinations. The
remote side supplies the bytes. The local picker supplies the path and name.

An unsaved file expires after 60 more seconds. Canceling the incoming file or
save picker, locking, disconnecting the viewer, or stopping the share discards it.

## Play one audio clip

During a view-only share, open the red badge and select **Allow one audio
clip**. Keep the panel and the viewer connection open. For 30 seconds, the
desktop accepts one upload from the same SSH account. The clip plays through
the active seat’s default sound output. It can contain up to two seconds
(384,000 bytes) of signed 16-bit little-endian stereo PCM at 48,000 Hz.

Prepare the raw clip on the viewer’s machine. For example, use FFmpeg to
convert the first two seconds of an existing audio file.

```sh
ffmpeg -i clip.wav -t 2 -f s16le -ac 2 -ar 48000 clip.pcm
```

In a second terminal, forward the private audio socket. Use the same account
and UID as the viewer. Copy the printed directory path for the upload command.

```sh
send=$(mktemp -d)
echo "$send"
ssh -N -L "$send/audio.sock:/run/user/1000/vinix-session.1000/screen-share-audio" user@vinix
```

Upload the clip after the person at the Vinix desktop allows it.

```sh
send=/path/printed/by/mktemp
curl -q --fail --http1.0 --max-time 40 --noproxy '*' \
    --unix-socket "$send/audio.sock" --header 'Expect:' \
    --data-binary '@clip.pcm' http://localhost/audio
```

The desktop first receives the complete clip in memory. An isolated worker
opens the active seat’s `/dev/dsp` with the same fixed format as the package
audio output portal. A successful request returns HTTP 204 after playback
drains. Each retry requires fresh local consent.

**Cancel viewer audio**, closing the panel, locking or leaving the desktop,
taking back control, display blanking and either connection dropping revoke
the transfer. The worker halts queued PCM when it observes revocation.

## Verification

```sh
v -gc none -manualfree -enable-globals -path '@vlib|@vmodules|.' test desktop/remoteshare
desktop/tools/test-window-experience.sh screen_share_clipboard screen_share_input screen_share_diagnostics
```

The socket tests exercise the permission mode, one-shot listener, approval,
denial and consent expiration, fragmented RFB handshake and commands,
view-only input handling, the ordered control queue and local revocation,
pixel format negotiation, display-size revocation, stalled connections, and
bounded clipboard encoding, consent and revocation. The Extended Clipboard
cases exercise fragmented UTF-8 messages, one-shot request and reply, viewers
with and without explicit capabilities, invalid encodings, oversized
decompressed payloads, and removal of expired or revoked transfers. They cover
connection teardown after canceling a partly sent clipboard packet. The file
test uses curl
to read the selected file, checks that replacing its pathname leaves the
offer pinned to the opened file, and checks request rejection, expiry and
one-shot delivery. The compositor tests
check application dispatch, release of mouse capture, local-only shell and
sharing controls, explicit installation of sensitive clipboard text, and the
local file picker confirmation and display-off revocation. They check that
canceling outgoing text preserves incoming consent and keeps the picture on
the same viewer connection. They also verify the file-transfer and clipboard
cancellation labels and their bundled font glyphs in all six languages.
The receiving tests cover actual curl uploads, fragmented and invalid HTTP
headers, expiry, discard, local-only save and refusal to overwrite a file.
The audio tests also check clip length and framing, local-only consent,
listener permissions, and cancellation while receiving.
The diagnostics fixture uses real Unix socket peers and the compositor's local
approval, keyboard and switch-user handlers. It checks event order and scope,
repeated teardown, viewer disconnect and an unapproved pre-handshake write.

The native interoperability fixture runs a stock LibVNCClient 0.9.15 viewer
against the production RFB server over a same-account Unix socket. Build the
`vncclient` static library with zlib enabled. Supply the source and build
directories as `LIBVNC_SOURCE` and `LIBVNC_BUILD`.
[LibVNCClient 0.9.15 sources](https://github.com/LibVNC/libvncserver/tree/LibVNCServer-0.9.15)

```sh
v -cc clang -gc none -manualfree -enable-globals -path '@vlib|@vmodules|.' \
    -cflags "-I$LIBVNC_SOURCE/include -I$LIBVNC_BUILD/include" \
    -ldflags "$LIBVNC_BUILD/libvncclient.a -lz" \
    -o /tmp/vinix-extended-client tests/remote-screen-sharing/extended-client.c.v
/tmp/vinix-extended-client
```

Run the socket and credential integration check with a built Vinix kernel.
The suite accepts `aarch64` and `x86_64` and uses the hardware-platform suite's
cross-compiler configuration.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/remote-screen-sharing/run.v \
  --arch aarch64 --kernel /path/to/kernel/bin/vinix --state-dir /path/to/results
```

The guest runs the production sharing server as UID 1000. It verifies that a
UID 0 socket peer is refused even when it can reach the endpoint. It then
approves a same-account peer, checks the RFB framebuffer bytes and control
events, and verifies that revocation preserves view-only access until the
share is closed. It checks one-shot clipboard transfers and revocation
over the same connection. Once the viewer sees an Extended Clipboard
announcement, the fixture cancels the send and checks that a late request
receives a framebuffer update, while the previously armed receive can still
deliver text to the local account.

The audio fixture rejects a different UID, revokes a partial upload and
checks that an upload connection closing during playback retires the worker.
It records a subsequent approved clip through VirtIO sound on AArch64 or
Intel HDA on x86-64. Check the WAV to confirm that the approved tone played
and that disconnecting cut the other tone short.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/remote-screen-sharing/check-audio.v \
  /path/to/results/screen-sharing/viewer.wav
```

The transport fixture uses the packaged OpenSSH server and a local approval
signal on both architectures. The AArch64 graphical fixture uses QEMU keyboard
and tablet input to approve the view-only share and lock the desktop with
Super+L. It verifies that the viewer receives a composed frame and then EOF
and that the greeter returns. This graphical run used the desktop build from
`f2cfd1d2e`, before clipboard support. The viewer runs inside the guest and
tunnels over loopback. [Packaged OpenSSH fixtures](../tests/remote-screen-sharing/ssh/README.md)

The graphical fixture also runs LibVNCClient on the QEMU host through
packaged OpenSSH in the guest. It checks the local consent gate, compares
the captured desktop to the local display, and verifies the viewer closes
after Super+L. This setup uses one physical machine.
[Third-party viewer fixture](../tests/remote-screen-sharing/ssh/README.md#third-party-client-outside-the-guest)

On 2026-12-01 the host tests passed with manual memory management, the
AArch64 desktop built as a static executable, and the QEMU socket checks
passed on both architectures. The implementation revision, kernel inputs,
guest build receipts, serial logs and `SHA256SUMS` are in
`~/.local/state/vinix/section18-screen-sharing.mh69sA`.

The control fixture passed on AArch64 and x86-64. The updated workspaces
and their verified `.inventory.json` receipts are under `~/.local/state/vinix`.

| Architecture | Workspace | Inventory SHA-256 |
| --- | --- | --- |
| AArch64 | `section18-screen-control-arm64` | `9ccbc0670318b0f672d53b782fe1490849a4b5e768df29e623443229bbb4fa8e` |
| x86-64 | `section18-screen-control-amd64` | `6f6f765b50da78cef882dac37d9677cbed07820d3387e0532b27d9d5db8b7bce` |

The clipboard tests passed on 2026-12-01 with nine native RFB tests, three
headless compositor tests, both focused translation tests, and the production
RFB backend on AArch64 and x86-64 QEMU guests. The workspace
`~/.local/state/vinix/section18-screen-clipboard.Cepn0Q` contains the logs,
kernel checksums, and tested source hashes based on revision
`b7a4e80873d09b6a1d030938a2350534a82dec16`. Its verified sibling
`.inventory.json` receipt has SHA-256
`4c9ffa7702db5de95daf495e4fa157a7e667a9c21f5b26038f1b2e9131f18c95`.

Ten native socket tests and five headless compositor tests passed for the
file offer, clipboard and input paths. The tested source hashes, patch and
logs are under `~/.local/state/vinix/section18-screen-file.iRLgc2`. The
verified sibling `.inventory.json` receipt has SHA-256
`4d817f6bc556a9976b5c4226c727a3410db4c21d0dd1262eea43f5e7a9bd10dd`.

The Unicode clipboard qualification on 2026-12-01 tested revision
`cf6a55fb655b2c67372b37962a79a85ac4d1bead`. Fourteen native RFB tests passed
under AddressSanitizer and UndefinedBehaviorSanitizer. The six clipboard
and two input headless compositor tests passed, as did the production
server checks in AArch64 and x86-64 QEMU guests. A stock LibVNCClient 0.9.15
viewer sent and received UTF-8 over the native Unix socket.

The checked archive `screen-unicode-proof.tar.gz` in
`~/.local/state/vinix/section18-unicode-clipboard` preserves the tested
patch, runner logs, complete guest workspaces, and input checksums. Its
SHA-256 is `b763343ef31504ea712c54ab68fee4ef0bc0a4b678d2163d165033b46147da91`.

### Viewer audio qualification

The December 1, 2026 run tested `885b2188f4b19fabe0a54b8d4309df10e9be8352`.
The screen-sharing socket tests passed under AddressSanitizer and
UndefinedBehaviorSanitizer. The package audio tests and the headless
compositor screen-sharing and input tests passed. Both QEMU guests refused
the other UID, canceled an in-progress clip and played a newly approved clip
after the worker released the device.

| QEMU output | Approved frames recorded out of 12,000 | Canceled frames recorded out of 48,000 |
| --- | ---: | ---: |
| AArch64 VirtIO sound | 12,000 | 1,024 |
| x86-64 Intel HDA | 12,000 | 462 |

The checked archive `screen-audio-verified.tar.zst` in
`~/.local/state/vinix/section18-screen-audio` preserves the complete guest
workspaces, waveform captures, source patch, logs and kernel checksums.
Its SHA-256 is `1ad1757801c26ae242703e814f5a6cd074838199b55aab135ba5e3ed1b238687`.

### Sharing activity qualification

Revision `286842419` passed the macOS headless compositor diagnostics, input
and clipboard tests and the native manual-free journal and RFB suites. The
compositor fixture used real Unix socket peers, input from a keyboard pipe
and the switch-user handler up to the login manager handoff. It checked the
records' order, private file mode, fixed fields and omission of unapproved
viewer traffic. A rebuilt diagnostics command listed all four event kinds.

Logs, the tested CLI and source pins are retained at
`~/.local/state/vinix/section18-screen-share-diagnostics.jH8GnW`. The verified
sibling `.inventory.json` has SHA-256
`b8c92e0bca0d6ae594bd1b2d5d8c688c1be3076c8599c138d9abb3922b5bdc34`.

### Clipboard send cancellation qualification

The December 2, 2026 run tested revision `3f34f73f4`. All 15 native socket
tests and the three headless compositor suites for clipboard, input and
diagnostics passed. The compositor used the local tray action and verified
the cancellation label in all six desktop languages. The partial-packet
case verified that cancellation closes the viewer's connection.

Vinix guests on AArch64 HVF and x86-64 TCG ran the RFB server as UID 1000
against a viewer in the same guest. The viewer received an Extended
Clipboard announcement, then the local controller canceled the send.
Its late clipboard request received no text. The same connection returned
the expected framebuffer bytes and delivered a separately approved inbound
clipboard transfer to the desktop account.

The complete results, source patch and input checksums are retained in
`~/.local/state/vinix/section18-screen-cancel.xIu802`. The verified sibling
`.inventory.json` has SHA-256
`70e62f1d24799e261861b2867cd7b91fc3bd0ba49153196a22738c49096ee915`.

### Transfer approval journal qualification

Revision `f324c62f0` passed all ten native headless compositor cases. The
clipboard, file and audio tests checked exact event counts at the local
approval points. Attempts made with the panel closed, remote pointer input,
and repeats while a transfer was pending left those counts unchanged. The
tests checked owner-only journal permissions and the fixed fields against
fixture text, file names and payloads.

The RFB transport suite and all 13 manual-free journal tests also passed.
The compositor suites used a private RAM-backed staging directory after the
standard wrapper ran out of disk scratch space. The source patch, input
hashes and logs are in `~/.local/state/vinix/section18-share-transfer-audit.7RSd6W`.
The verified sibling `.inventory.json` has SHA-256
`04a8a566aaae3f2bbe5c9786eb6a38452a69cc7d465444cac8d353ceb36a9d9d`.

### Transfer cancellation journal qualification

Revision `c165a2727` passed all ten headless compositor cases. The tests
used the panel controls to cancel a pending Extended Clipboard send, an
in-progress download, an unsaved incoming file and a waiting audio
grant. Each action contributed one record and repeating it added no
records. Remote input and automatic cleanup left the cancellation counts
unchanged. The private records used mode `0600`, the fixed
`screen-share` component and zero PID and numeric detail. Tests checked
that private text and file details stayed out of records and aggregate
export.

All 15 native RFB transport tests, 15 manual-free journal tests and the
legacy event compatibility test passed. The existing transport scenario
passed on AArch64 HVF and x86-64 TCG with the retained screen-sharing
kernels. Both guests exercised clipboard and audio revocation, then
powered off.

The commands, source patch, input hashes, compiled guest workspaces and
logs are in `~/.local/state/vinix/section18-share-cancellation-journal.8dNKm9`.
The verified sibling `.inventory.json` has SHA-256
`25b99bf5e180a4110d45ea9f4f6d04bd6ee0d1b050c04829d02e69c0471c0b78`.

### File transfer outcome qualification

Revision `98a6792d7` passed all ten headless compositor cases. The file
cases checked one completion after the full outgoing response and one save
record after a binary upload was saved through the local picker. Rejected
requests, incomplete sends, occupied destinations, cancellation and display
shutdown produced zero success records. The journal used mode `0600`, the
fixed `screen-share` component and zero PID and numeric detail. The tests
checked that the journal and count-only export omitted paths, filenames
and file contents.

All 15 native RFB transport cases, 15 heap-tracked manual-free journal
cases and the legacy event compatibility case passed. The packaged OpenSSH
transfer fixture passed on AArch64 HVF and x86-64 TCG. Both guests checked
one-shot downloads, local approval before saving uploads and permission
denial for the second authenticated account.

The commands, source patch, input checksums and complete guest workspaces
are in `~/.local/state/vinix/section18-share-file-outcomes.aZYAF1`. The
verified sibling `.inventory.json` has SHA-256
`eb389903ee19c07fae656416ad71cb7e48d79dcb43957c7eac6e8972f40bdd03`.

### Viewer audio playback journal qualification

Revision `e8c2b527b` passed 16 native transport cases, 15 heap-tracked journal
cases, the legacy event compatibility case, and 10 headless compositor cases.
The response-queue test reported one playback completion while the HTTP reply
was still blocked. Worker failure and local revocation produced zero
completions.

The direct AArch64 VirtIO sound and x86-64 Intel HDA guests each recorded
all 12,000 approved frames and only a short prefix of the disconnected
sender’s clip. Both guests checked that only the completed playback signaled
an outcome.

The graphical OpenSSH fixtures on both architectures checked one completion
in the owner-only journal after playing one clip and locking during the next.
The record used the fixed `screen-share` fields with zero PID and numeric
detail. Both recordings contained the approved tone and no frames from the
locked clip’s tail. The initial x86-64 run reached public-key acceptance
before its forwarding deadline expired. The final fixture passed with a
longer, bounded SSH setup window.

The source patch, checksums, desktop builds, boot workspaces and captured
audio are in `~/.local/state/vinix/section18-audio-playback-journal.mbiMnX`.
The verified sibling `.inventory.json` has SHA-256
`a39692ef981746f10f118089c39bab123c61c2ace612c26953e15a53f9089700`.

### Clipboard outcome journal qualification

Revision `d2e77e91e` passed all 18 native RFB transport cases, 15
heap-tracked journal cases, the legacy event compatibility case and ten
headless compositor cases. A fresh diagnostics build recognized both result
events. The transport tests forced a stalled partial write, then completed it
once while the viewer disconnected. Expiry, cancellation and a closed viewer
before the write yielded zero completions.

The headless desktop checked one record per completed legacy or Extended
Clipboard send and one after the user explicitly copied the viewer text into
the sensitive session clipboard. An Extended Clipboard announcement, a late
request after cancellation, automatic revocation and a repeated local action
left the outcome counts unchanged. The owner-only journal used the fixed
`screen-share` fields with zero PID and numeric detail. Its rows and aggregate
export excluded the fixture text.

The direct RFB fixture passed as an ordinary account on AArch64 HVF and x86-64
TCG. Both guests checked the legacy and Extended payloads, duplicate requests
and cancellation. The source patch, reusable input checksums, focused test
logs and complete guest workspaces are in
`~/.local/state/vinix/section18-clipboard-outcomes.xBCcQP`. The verified sibling
`.inventory.json` has SHA-256
`d9ac87ca79d5b967b9d0de1bc56a4ec87f27303929f2b68cfe32de8ed15cd5d5`.
The sibling `.compositor-regressions.log` also contains the remote input and
journal lifecycle cases. Its SHA-256 is
`b5d7f71fe998bedd5aa83dcea502bb632aabb47cb76b0b29b23098544a0900cd`.
