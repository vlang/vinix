# M1 Air Wi-Fi

The M5 has another chip and another driver: [Apple's N1](apple-n1.md).

The experimental BCM4378 driver supports firmware loading, reversible radio
on/off, asynchronous scans and WPA2 association. An authenticated link attaches
to Vinix's IP stack, including DHCP. Physical firmware boot, scanning and
association still need validation after booting the patched kernel on the M1.

See [build, validation and hardware bring-up instructions](../tests/m1-wifi/README.md).

A failed boot-time probe now reports its error and stage alongside the
diagnostic-device message. The stages distinguish loader endpoint ownership, PHY
clocks, port/link readiness, PCI identity, interrupt capabilities, BAR sizing
and assignment, DART setup, protocol resources and chip/OTP discovery. This is
separate from firmware loading; a probe failure occurs before any bundle upload.

Hardware probing remains opt-in with `vinix.apple_wifi=1`; firmware is not
included. The normal `desktop` and `desktop-drivers` deployments now supply
that argument, and `scripts/kek.sh desktop-wifi` names the Wi-Fi-only choice explicitly.
Direct deployments can pass `scripts/deploy-m1-efi.sh --apple-wifi`. A boot without one
of those choices intentionally has no `/dev/wlan0`.

The desktop initramfs includes the target `wifi-ctl` utility. To make a locally
packaged, matching bundle available at boot, build with
`VINIX_WIFI_BUNDLE=/path/to/wifi-bundle ./scripts/build-desktop-aarch64.sh` or pass
`--wifi-bundle=/path/to/wifi-bundle`. The build requires all five package files,
and init runs `wifi-ctl load /usr/share/vinix/wifi` before starting the desktop.
The loader rechecks the bundle manifest against the detected chip and refuses a
mismatch. Without a bundle, Settings reports that firmware still needs loading.

Who is signed in at the machine may open `/dev/wlan0`, to see its state, switch the
radio, scan and join a network. Loading firmware, raw frames and `stop` need
`CAP_NET_ADMIN`.

Once matching firmware has loaded, the desktop's **Settings > Wi-Fi** pane can
turn the radio on or off, scan and connect to a secured network. Select
**Connect** beside the network and enter its Wi-Fi password. The terminal
command `wifi-ctl join 'SSID'` also prompts for the passphrase with echo disabled.
`/dev/wlan0` remains the control/raw Ethernet ABI; applications use the IP stack
after association.

After a successful WPA2 connection on the M1, Settings and `wifi-ctl join`
remember the last network for the signed-in account. The account's home holds
a private `~/.vinix-wifi` file with the SSID and the derived WPA2 key. This
key can authenticate to that network and should be treated as a secret.
On the next desktop sign-in, Vinix reconnects in the background when it finds
the saved secured network and the radio is on. A persistent home is required
for this to work across reboots. Use `wifi-ctl forget` as that account to clear
the saved connection.

## What the M1 needs before the link comes up

Until November 30, 2026 the driver could not have worked on the hardware, for two
reasons found by comparing it with the machine:

- **Power.** The port's `pwren-gpios` in the J313 device tree is pin 13 of the SMC.
  Neither m1n1 1.4.21 nor its U-Boot drives it, so the chip had no power and the
  link would not train. The kernel now writes the SMC key `gP0d` while PERST# is
  held, and releases PERST# 100 ms later, in the order of Linux's `pcie-apple.c`
  and with the command of its `gpio-macsmc.c`. That needs the SMC client, so
  `vinix.apple_battery=0` and `vinix.apple_smc=legacy` leave the chip as it is.
- **Memory type.** The chip's BARs were mapped Device-nGnRnE. macOS lists
  `0x6c0000000`, 1 GiB, in `/defaults` `pmap-io-ranges` with the flag m1n1 maps
  Device-nGnRE; the other kind ends in an SError. `map_mmio_posted` maps them so.
  The configuration space, the port, the PHY and the DART are not in that list.

A deployment with Wi-Fi adds a second boot entry, "Vinix without Wi-Fi", and shows
the menu for five seconds.

## First run on the M1, November 30, 2026

`7427c449a`, with the GPU and the SSD on. The chip took power through SMC pin 13, the
link trained, and PCI identity, BARs and DART were set up. The probe then ended with
error -6 at stage 12 (chip inventory or OTP), and the kernel died of an SError
(`esr=0xbe000000`) in the boot thread, just after the SSD's partitions were listed and
before its volume was mounted.

The probe could not have passed. The driver required an ARM CA7 and a SYSMEM core, and
the BCM4378 has neither, which is this error. (So is a chip ID that reads wrong, and
that boot did not say which: whether the chip answered at all is not known yet.) Its
firmware programs an MPU (`c6` region registers) and no
translation tables, so the CPU is an ARM CR4 with tightly coupled memory. The driver
now takes either, finds the size of the memory from the CR4's banks, and reads the core
table as Linux does, which skips the upper half of 64-bit addresses. It also takes
firmware that wants more receive buffers than there are.

The SError is not. An identical one ended a boot without Wi-Fi the day before. A fatal
report now names the CPU, the address its L2 cache recorded as at fault, and the callers
of the interrupted code. `vinix.serror=report`, which deployments with Wi-Fi set, reports
the first eight such errors taken in the kernel and carries on. Two things that might
have caused it are gone: a power domain that is on is left as it is, since the SSD's
controller shares them, and a chip that cannot be brought up is held in reset and loses
its power.

### Second run, the same day

The kernel of `491f4a90a` with the same image. The chip was detected: its CR4, core table
and OTP were read. The same SError came, was reported and survived, and the SSD volume
was mounted. The report gave its address, physical `0x80000`, and the boot thread. It was
not Wi-Fi's: kernel threads ran with the kernel's own table, of 4 KiB pages, in TTBR0,
which is set up for 16 KiB ones, and since `9b08f58e9` put four kernel tables in a page
the CPU could take what followed one for a table. In QEMU 16 GiB of low addresses
translated in a kernel thread. They have an empty table there now, and none does.

Starting the firmware ended in an abort, reading register `0xe64` of the PCIe core after
the chip's reset. That step came from the macOS driver; Linux has none and the driver
does without it now. It also reaches the PCIe core's registers through the window, as
Linux does, rather than 8 KiB into BAR0. With `vinix.serror=report` a refused read of a
device register gets all ones, so that a driver fails where the machine would stop.

A failure now prints how far the chip got and what it answered there (`wifi: chip step`),
and the state of the link.

The J313 firmware bundle captured for the desktop deployment contains a space
before the `=` on its `slice/1/olpc_thresh2g` NVRAM entry. Testing the captured
file on the host reproduced error `-1` in the old packer. The packer now
strips spaces or tabs before the separator and compares canonical keys for
duplicates. The firmware bundle can retain the captured text as supplied.

### Firmware startup timeout

With the NVRAM fix, the J313 reached chip step 18 and timed out with error
`-4`. The final word of TCM still held the uploaded NVRAM token (`0xf87c0783`)
on the last poll (`0x1f3`), so the firmware had not published its shared-memory
address.

The boot path now follows [Asahi's PCIe watchdog sequence](https://github.com/AsahiLinux/linux/blob/asahi/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c)
when the ChipCommon revision is 65 or newer. It selects the reset bits from
the PCIe revision and acknowledges pending mailbox interrupts before releasing
the firmware CPU. The new protocol assertions fail against `938b2eeea`; all 26
protocol groups pass with the reset change on the host and in an AArch64 QEMU
guest. All eight platform groups pass on the host. The linked kernel verifier
reports the same two undefined weak network hooks in the new and previously
installed kernels.

The test kernel uses the previously deployed `6b56667b9` base with the NVRAM
and reset changes. Logs, test receipts, and the deployment bundle are retained
with checksums in `~/.local/state/vinix/m1-wifi-reset.iV8x1l/`. The new sequence
still needs a hardware boot to confirm the outcome.

### Omarchy's Apple Silicon Wi-Fi path

Omarchy gets the Apple vendor firmware from the Asahi installer and makes it
available from the EFI partition during early boot. Its `linux-aurora` kernel
uses `brcmfmac` for the BCM4378. The driver resets the chip and polls for the
shared-memory address with the same five-second deadline. [Omarchy's install
flow](https://github.com/omacom/omarchy-mac-pkgs/blob/main/mac-manual/content/09-install-flow.md),
[Aurora PCIe driver](https://github.com/omacom/linux-aurora/blob/integration/aurora/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c)

Aurora puts the device-tree MAC address into NVRAM before releasing the
firmware CPU. The captured J313 board file has no `macaddr` entry. Vinix now
adds its validated device-tree address when packing the boot NVRAM, replacing
any single address in the board file before recalculating the length token.
[Aurora's NVRAM packer](https://github.com/omacom/linux-aurora/blob/integration/aurora/drivers/net/wireless/broadcom/brcm80211/brcmfmac/firmware.c)

Omarchy's recovery service reloads `brcmfmac` if Wi-Fi fails to reconnect after
resume. [Omarchy's resume service](https://github.com/omacom/omarchy-mac-pkgs/blob/main/omarchy-mac/bin/omarchy-wifi-resume-fix)

The new NVRAM fixture fails against `54d221b2f` and passes on the host and in
an AArch64 QEMU guest. A host check on the captured J313 board file produced
7,720 bytes with one MAC address and a valid length token. Evidence is retained
with checksums in `~/.local/state/vinix/m1-wifi-nvram-mac.PLIFBN/`. The effect on
the firmware startup timeout still needs a hardware test.

## Capture the running Mac's firmware selection

While the J313 is running macOS and its Wi-Fi firmware is loaded:

```sh
build-support/run-v-tool.sh tools/m1-wifi/capture.v \
  sergey@macbook-air-sergej.local /path/to/new-wifi-bundle
VINIX_WIFI_BUNDLE=/path/to/new-wifi-bundle ./scripts/build-desktop-aarch64.sh
```

The V capture tool reads the live `AppleBCMWLANCore` selection and the device
tree, then copies only the four requested files from `/usr/share/firmware/wifi`.
It checks the model, chip, silicon, board, module, vendor, module revision and
antenna against the selected filenames. It writes a manifest, payload hashes
and `macos-selection.json`; it does not synthesize a successful Vinix probe or
save SSIDs or credentials. It makes no changes to the running radio. Vendor
firmware remains local and must not be committed. The kernel independently
compares the manifest with the device's OTP and boot device tree.

## BCM4378 startup findings, 2026-10-18

The live MacBookAir10,1 reported B1 silicon, module RASP, revision 6.11, vendor
`m`, antenna X3 and board Shikoku. Its selected files were:

| Purpose | Path below `/usr/share/firmware/wifi` |
| --- | --- |
| Firmware | `C-4378__s-B1/shikoku.trx` |
| NVRAM | `C-4378__s-B1/P-shikoku-X3_M-RASP_V-m__m-6.11.txt` |
| Regulatory | `C-4378__s-B1/shikoku-X3.clmb` |
| Power limits | `C-4378__s-B1/shikoku-X3.txcb` |

The firmware is a 1,480,718-byte raw image, version
18.20.480.2.7.8.187, FWID 01-4030d7ca. Bytes 108..115 contain `0xfa`, not a
`RAMS` header. Vinix previously rejected it before upload. RAM size now defaults
to the discovered SYSMEM banks; an optional RAMS override remains subject to
the existing size, alignment, BAR and payload bounds checks. This agrees with
[upstream brcmf_pcie_adjust_ramsize](https://github.com/torvalds/linux/blob/master/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c).

The active macOS kernel UUID was `527D5275-825C-3A45-AA90-5021F6817874`,
macOS build 25D771280a. The extracted AppleBCMWLANBusInterfacePCIe UUID was
`F80C97FE-5626-3640-8307-17113A61CFDF`, Mach-O SHA-256
`1f5a4d1c8b45606ab79747fc6a9b1f579175c53db6f9795f020c3df6d044d7a8`.
Its `AppleBCMWLANChipManagerPCIe4378::prepareHardware` at
`0xfffffe00095744a4` maps core ordinal 6, reads offset `0xe64`, clears bits
1:0 and writes mode 1, preserving the remaining bits. The core table at
`0xfffffe000730776c` maps ordinal 6 to PCIe at `0x18010000`.
Vinix performed that preparation after the watchdog reset until it ran on the hardware,
where reading the register ends in an abort (see above).

The same binary's memory table at `0xfffffe00073078a4` confirms RAM base
`0x352000`, size `0x1ce000`, matching Vinix's load address and the bank-based
layout. Proprietary kernel/firmware dumps and raw IORegistry captures are not
part of the repository.

Validation includes the existing 26 protocol groups and 100,000 parser
mutations under ASan/UBSan, ARM64 guest execution, eight PCIe/DART policy
groups, host packaging checks and both kernel architectures. Added cases cover
headerless firmware, invalid RAMS sizes, missing RAM banks, preservation of
unrelated PCIe bits and an ignored preparation write. These simulated tests
do not establish physical radio operation.
