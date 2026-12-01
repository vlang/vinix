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

3. Connect an RFB 3.8 viewer to `127.0.0.1` on port `5901`. The Vinix desktop
   asks the person at the local screen to approve the connection. The invitation
   is open for two minutes and expires 30 seconds after a viewer connects if
   the local user hasn't approved them.
4. To end the connection, select the red **Sharing screen** taskbar button and
   choose **Stop sharing**. **Super+L** or **Switch user** also ends the share
   before handing the seat to the password greeter. Resuming the session
   requires its account password and a new invitation for sharing.

The share closes when the display blanks, its dimensions change, an application
takes over the physical display, or the desktop exits. It streams the composed
desktop at up to 640 × 480 and five frames per second. The viewer can see the
whole desktop. Keyboard, pointer, clipboard, file and device redirection are
disabled in this view-only session.

## Verification

```sh
v -enable-globals -path '@vlib|@vmodules|.' test desktop/remoteshare
```

The socket tests exercise the permission mode, one-shot listener, approval,
denial and consent expiration, fragmented RFB handshake and commands,
view-only input handling, pixel format negotiation, display-size revocation
and stalled connections. A full guest qualification also exercises SSH through
the installed server, the taskbar consent and stop controls, and Super+L with
a viewer connected.
