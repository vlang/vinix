# Vinix Installer for Apple M1

This is a native macOS app written in V with ui2. It discovers the internal
startup disk and m1n1-bootable external USB disks, asks for an allocation, and
drives the supported Asahi installation machinery with a Vinix boot payload.

The installer is intentionally limited to the original Apple M1, which is the
Apple Silicon generation currently supported by Vinix. It refuses M1 Pro/Max,
M2, M3, M4, M5, Intel, virtual disks, and unsupported external-disk topologies.

## Build

Only V and ui2 are needed to build the small network installer:

```sh
git clone https://github.com/vlang/ui2 third_party/ui2
make macos-installer
open "build/vinix-installer/Vinix Installer.app"
```

The normal build contains the app, native V installer policy and support scripts. During
installation it displays byte and percentage progress while downloading the
approximately 1 GB `Vinix-M1-Payload.zip` from the rolling GitHub release, then
verifies its pinned SHA-256 checksum before any disk changes. A local checkout
automatically supplies its existing boot files
for development. To create an offline app instead, build the ARM64 desktop and
Limine and explicitly bundle the payload:

```sh
./scripts/build-limine-aarch64.sh
PROD=1 ./scripts/build-aarch64.sh --no-userland --no-iso
./scripts/build-desktop-aarch64.sh --compact-initramfs
VINIX_INSTALLER_KERNEL="$PWD/build-aarch64-kernel/bin/vinix" \
    ./scripts/build-macos-installer.sh --with-payload
```

Set `VINIX_INSTALLER_PAYLOAD_DIR` with `--with-payload` to bundle a previously
packaged directory containing `BOOTAA64.EFI`, `limine.conf`, `vinix`, and
`initramfs.tar`.

After rebuilding the OS image, package its downloadable payload with
`VINIX_INSTALLER_KERNEL="$PWD/build-aarch64-kernel/bin/vinix" make macos-installer-payload`.
Copy the printed checksum to `PAYLOAD_SHA256`
in `fetch-vinix-payload.sh` and the printed byte count to
`payload_download_bytes` in `main.v`, rebuild the small app, then replace the
payload asset and its `.sha256` file on the rolling release.

Every installer-source change on GitHub builds the small DMG on an Apple Silicon runner.
Commits to `master` replace `Vinix-Installer-M1.dmg` and its checksum on the
rolling `m1-installer-latest` release. The permanent download URL is:

<https://github.com/vlang/vinix/releases/download/m1-installer-latest/Vinix-Installer-M1.dmg>

The app is ad-hoc signed for local development. Public distribution still
requires signing with a Developer ID certificate and Apple notarization.

## First app launch

Apple does not provide Developer ID distribution or notarization with a free
developer account; eligible organizations can separately apply for a program
fee waiver. The DMG therefore includes `READ ME FIRST.txt` with Apple's
supported one-time override for an app from an unidentified developer:

1. Try to open **Vinix Installer**, then dismiss the warning.
2. Open **System Settings > Privacy & Security**.
3. Scroll to **Security**, click **Open Anyway** next to Vinix Installer, and
   confirm **Open**.

macOS saves the exception for later launches. Do not instruct users to disable
Gatekeeper globally or remove quarantine attributes; the per-app override keeps
the rest of the Mac's protections enabled.

## What changes on disk

An internal install shrinks only the APFS container that contains the booted
macOS. Asahi's current safety calculation must still leave at least 38 GB of
usable macOS space, and any APFS or snapshot constraint stops the install before
partitioning. An external install erases that entire selected disk; the native
confirmation names it explicitly.

Choose **Install on the internal SSD** to keep files, settings and apps across
boots. The allocation contains the 2.5 GB macOS stub, a 4 GB EFI System
Partition (ESP), and a dedicated system partition that takes the remaining
space. Asahi creates the partitions and prepares the ESP. On the first Vinix
boot, Vinix formats the new system partition as VJFS and copies the desktop
onto it. Subsequent boots use it as the writable root. The installer binds the
boot entry to the new partition's unique GPT identifier.

Choose **Run from initramfs** for a temporary desktop session. This keeps the
macOS stub and expandable ESP layout and is also available for supported
external USB disks. Changes made in this mode are lost at restart. Both modes
keep m1n1 stage 2, U-Boot, device trees, extracted Apple firmware, Limine, and
the boot files on the ESP.

SSD mode requires an updated M1 payload. Until the rolling download has been
rebuilt from this source, use the offline build above or point
`VINIX_INSTALLER_PAYLOAD` at an SSD-capable payload. An older kernel is refused
before the installer asks for administrator access.

Disk mutation and boot-policy authentication are performed by the upstream
[Asahi installer](https://github.com/AsahiLinux/asahi-installer). The wrapper
pins and SHA-256-verifies installer v0.9.1 and the 2026-09-05 UEFI-only m1n1
package before running either. Administrator and Apple machine-owner passwords
are read by the upstream terminal UI and are never passed through the V app.
The first-party policy is implemented in [V](asahipolicy/README.md). The verified
upstream archive retains its own third-party CPython framework and modules.

## First boot

The normal macOS flow must end in a full shutdown, not a warm restart. The
terminal prints these instructions before asking to shut down:

1. Wait at least 25 seconds after the Mac turns off.
2. Press and hold the power button until startup options appear.
3. Select **Vinix**.
4. Complete Apple's one-time **Finish Installation** recovery screen.

If the install is run from the paired recovery environment and can finish in
one stage, it offers a restart and still prints the startup-options instruction.

For an SSD installation, choose **Vinix on SSD** in Limine and keep the Mac
connected to power while it copies the system. If the first boot is interrupted,
choose **Vinix on SSD** again to retry. The **Run Vinix from initramfs** boot
entry starts the temporary desktop without enabling SSD access. Use it if the
SSD boot reports an error. Physical SSD installation requires an original M1
and is still experimental. See [ANS storage documentation](../../docs/apple-ans-rw-root.md).

## Verification

```sh
V=/path/to/v ./installer/macos/test.sh
./scripts/build-macos-installer.sh
```
