# Apple Studio Display on the M1 Air

Vinix can use an Apple Studio Display as its framebuffer output when the
Apple boot firmware and the m1n1/U-Boot chain have established the
Thunderbolt/USB-C scanout. Vinix preserves the firmware display timings.

The `desktop` deployment profile uses `vinix.display=auto`. It selects the
largest usable firmware framebuffer and monitors both CD321x Type-C ports.
When booting on the panel alone, it starts internal DCP for brightness and
panel modesetting. When firmware supplies an external scanout, Vinix uses it
and leaves internal DCP off.

The monitor polls every 100 ms and debounces transitions for 500 ms. An
automatic first-attach restart requires DisplayPort negotiation or HPD on a
port observed physically unplugged since boot. This keeps an attachment that
negotiates late after reboot from triggering another restart. The explicit
Studio Display profile also accepts Thunderbolt or USB4 negotiation as an
attach signal. The aggregate state is readable from `/dev/display-hpd` as
`connected`, `disconnected`, or `unavailable`.

The behavior depends on the framebuffers available at boot.

- If firmware exposes two independent, reserved RGB framebuffers on the
  M1 Air, and exactly one has the panel's 2560×1600 geometry, Vinix routes
  `/dev/fb0` and the console to the external surface on attach and back to
  the panel on detach. Existing mappings stay on their original surfaces.
  The desktop reopens the device on its next output check and keeps the
  session running.
- When firmware handed Vinix the Studio Display framebuffer, unplugging and
  reconnecting it keeps the same single output and repaints an idle console
  without rebooting.
- When firmware supplied only the M1 Air's 2560×1600 panel, a qualifying new
  attachment triggers a warm reboot. Leave the cable attached so iBoot and
  m1n1 can train the link and expose the external framebuffer on the next
  boot. Set `vinix.display_coldplug=off` to keep monitoring and turn off the
  restart.

For cold-attach recovery, Vinix shuts down ANS storage first and cancels the
reboot if that shutdown fails. Recovery is restricted to the exact base-M1 Air
panel mode. An unknown framebuffer is
never rebooted. On a MacBook Air, clamshell mode remains the most reliable way
to make firmware choose the Studio Display as the single boot output.

Save work before connecting the display to an internal-panel boot. Persistent
ANS writes are drained, but applications are not given a shutdown notification
and volatile desktop state is lost in the warm reboot.

Use an m1n1 build with its external-display initialization enabled. Its boot
log should say `display: Display is external` before U-Boot starts; that is the
point where the Type-C link, external DCP and scanout are prepared for Vinix to
inherit.

## Build and deploy

Deploy with `sudo ~/code/kek.sh desktop` and choose **Vinix** for automatic
switching. The default deployment uses the built-in-panel profile.
**Vinix on Studio Display** uses the same desktop image with the explicit
external profile.

For an already installed image without that menu entry, select **Vinix**
in Limine and press **E**. Append the following to the `cmdline:` line,
then press **Ctrl+X**. Leave the display connected while booting.

```text
vinix.display=external vinix.display_hotplug=1 vinix.display_coldplug=reboot vinix.apple_dcp=0
```

To make Studio Display the default output entry, deploy the external-display
profile.

Build the desktop image and the AArch64 kernel as usual:

```sh
./scripts/build-desktop-aarch64.sh --compact-initramfs --without-vendetta
make -C kernel ARCH=aarch64 CC=clang
```

Deploy with the external-display handoff flag:

```sh
./scripts/deploy-m1-efi.sh --apple-studio-display --desktop-initramfs /Volumes/EFI
```

On the development M1 configured by `scripts/kek.sh`, the shorthand is:

```sh
sudo ~/code/kek.sh studio
```

`--external-display` is an equivalent generic spelling. Both spellings:

- remove Limine's `1024x768x32` mode request so the native firmware mode is
  not disturbed;
- add `vinix.display=external` to make Vinix choose the largest valid GOP
  framebuffer (the later GOP wins a resolution tie);
- add `vinix.display_hotplug=1` to monitor both CD321x Type-C ports and publish
  their aggregate debounced display-attach state as `/dev/display-hpd`;
- add `vinix.display_coldplug=reboot` so a first connection after booting on
  the M1 Air panel restarts once with the cable present; use
  `vinix.display_coldplug=off` as a later command-line token to disable this;
- add `vinix.apple_dcp=0` and enforce that override in the kernel, because the
  current experimental DCP driver binds the built-in panel and can reset the
  display fabric underneath the inherited external scanout;
- register `/dev/fb0` for the selected output. With two eligible surfaces the
  name follows the debounced external connection state.

The expected kernel lines are:

```text
framebuffer: selected GOP 1/1, 5120x2880x32 (external handoff)
display: external GOP handoff active; native DCP probe disabled
apple-typec: port 0x38 status=0x........ data=0x........
apple-typec: port 0x3f status=0x........ data=0x........
apple-typec: polling 2 Type-C ports on I2C 0x235010000
```

The GOP number and mode depend on what firmware exposes. When both panel and
external surfaces qualify, the kernel logs
`display: internal and external firmware framebuffers available for live switching`
and logs the selected surface after each change. Verify that the console and a
running desktop follow attach and detach without restarting. Check that any
windows open before the switch are still present after it.

If Vinix boots with only the internal framebuffer, the expected attach lines are:

```text
apple-typec: external display attached (debounced Type-C mode)
display: first post-boot Studio Display attach; rebooting once for firmware link training
```

The next boot should report a 5120x2880 external GOP. If it returns to the
internal panel, the boot firmware did not select the attached display; close
the lid or select the external display in the boot environment and try again.

If connecting after boot produces no attach line, compare the two raw `port`
lines before and after connecting. At least one must change. If neither changes,
or only one port was logged before the `polling 2` line, capture those exact
lines: they distinguish an I2C/controller failure from an unrecognized Type-C
negotiation.

## Current boundaries

- Unplug/replug of the firmware-established Studio Display output is
  supported. Vinix retains the framebuffer, observes HPD, and repaints its
  text console when the link returns.
- A first connection after Vinix booted with only the internal framebuffer is recovered by
  an automatic warm reboot. There is no external GOP surface before that
  reboot, so the screen does not switch in place.
- On a two-surface handoff, live switching selects a firmware scanout at its
  existing timing. With a single surface, switching outputs still requires
  firmware to select the other connector on a new boot.
- The display's speakers, camera, microphones, and downstream USB hub are not
  part of framebuffer handoff support.
- If the Studio Display never shows the firmware/U-Boot UI after recovery, no
  external GOP exists for Vinix to inherit. An in-place attach in that state
  needs the Apple HPM Type-C, ATC PHY/crossbar, external DCP, and DPTX protocol
  stack. Aurora's base-M1 device tree describes the separate external DCP and
  routes for both ports. [Aurora M1 laptop display routing](https://github.com/omacom/linux-aurora/blob/bed544bdf93a496ebf70ba180923bab12b6e01cf/arch/arm64/boot/dts/apple/t8103-jxxx.dtsi#L187)

For a failed hardware boot, first use the normal `diag`/`halt` modes described
by `scripts/kek.sh` to confirm the kernel is entered. If the internal panel shows the
`external handoff` line again after automatic recovery, firmware exposed only
that panel; make the Studio Display the active boot output before retrying.
