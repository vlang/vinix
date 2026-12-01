# Screen sharing

An ordinary graphical login can share its desktop with one viewer at a time.
The compositor uses a private Unix socket. OpenSSH authenticates the remote
login and encrypts the connection to the machine.

1. On Vinix, open the taskbar's **Capture** menu, then choose **Screen sharing**
   and **Invite an SSH viewer**. Capture may be in the hidden icons menu.
2. On the viewer's machine, open an SSH tunnel using the same Vinix account.
   In this example, `1000` is the UID of the graphical account. Run `id -u` on
   Vinix to find that account's UID. The SSH service must allow local Unix
   socket forwarding for this account.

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
choosers require local input. Clipboard, file and device redirection stay off.

## Verification

```sh
v -enable-globals -path '@vlib|@vmodules|.' test desktop/remoteshare
desktop/tools/test-window-experience.sh screen_share_input
```

The socket tests exercise the permission mode, one-shot listener, approval,
denial and consent expiration, fragmented RFB handshake and commands,
view-only input handling, the ordered control queue and local revocation,
pixel format negotiation, display-size revocation and stalled connections.
The compositor test checks application dispatch, release of mouse capture,
and refusal to route remote events to local shell or sharing controls.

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
share is closed. End-to-end qualification still requires an
installed SSH server and the graphical consent, stop and Super+L controls.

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
