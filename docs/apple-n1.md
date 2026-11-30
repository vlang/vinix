# Wi-Fi on the M5: Apple's N1

The M5 Pro and Max (T6050) have no Broadcom chip like the M1's but Apple's N1
("Centauri"), a PCIe device of three functions: Control, Alpha (Wi-Fi) and Beta
(Bluetooth, left alone). Its firmware runs from the host's memory, pages to it, and does
authentication, association, SAE and the key handshakes itself.

**It has not run on an M5.** Everything below is tested against models of the hardware;
the last section says what they cannot show.

## Using it

1. Make the firmware file from the macOS of the same Mac. It is Apple's, stays on the
   Mac, and is in neither the repository nor any release:

   ```
   tools/apple-n1/firmware j716c-ftab.bin
   ```

   It is the image macOS has for every N1 (`Centauri/ftab.bin` on the Preboot volume)
   with the ticket of the Mac model behind it and named in its header. Nothing in it is
   particular to one Mac.
2. Put it into the image: `apple-boot/build-image --n1-firmware j716c-ftab.bin`, or
   `scripts/build-desktop-aarch64.sh --n1-firmware=j716c-ftab.bin`. The kernel reads
   `/lib/firmware/apple/centauri/<model>-ftab.bin`.
3. Boot with `vinix.apple_wifi=1`. For a first boot leave the SSD off (no
   `vinix.apple_ans=1`): it hangs on the same PCIe controller.

The kernel then prints lines that begin with `n1:`, one per step, and at the end how
many networks the first scan heard. `/dev/wlan0` is that of the M1
([Wi-Fi](apple-wifi.md)): Settings and `wifi-ctl` work with it unchanged, but there is
nothing to upload, and `wifi-ctl load` does not apply. WPA2 and WPA3 networks with a
passphrase can be joined; open ones are refused, as on the M1.

## How it is made

| | |
| --- | --- |
| `kernel/apple/n1/port` | port 0 of `apcie0`: power, the shared PHY, the link, bus numbers, BARs, routes, the DART, where interrupts go, and the link's way down and up that the N1 needs after its ROM. Without a kernel |
| `kernel/apple/n1/board` | finds all of that in iBoot's tree and gives the former its registers and memory |
| `kernel/apple/n1/bus` | what the radio needs of whatever the chip is plugged into |
| `kernel/apple/n1/radio` | starting the firmware, the rings, commands, scanning, joining, frames. Without a kernel |
| `kernel/apple/n1/n1.v` | the one thread that owns the chip, and what the IP stack and `/dev/wlan0` ask of it |
| `kernel/wpapsk` | the WPA2 key derivation, shared with ath10k |

**Interrupts.** None are taken: the thread looks at the rings, every millisecond while
frames come and go, every 4 ms while a link is up, every 20 ms otherwise. No N1 is known
to run with its messages off, so each function writes its own into a page of memory that
nobody looks at but the report of a failure, which prints the last one. This is how Linux
ran the T8142's N1 before it had an interrupt controller for it.

**The SSD.** It hangs on the same controller. Its registers (ANS, NVMe, the SART and the
power domains) are read before the first write and compared after each step that touches
anything shared; a difference stops the port there.

**Failures.** As in m1n1, the first value that is not the expected one ends it. Nothing
is tidied up but DMA, which is off from then on; a restart is the way back. The screen
says at which stage, over which register and what it read.

**What the chip says is not trusted.** Lengths, offsets, indices and elements are checked
before they are used, each word is read once, and what it can make the driver do in one
call is bounded. It reaches memory through the DART only, at addresses that hold nothing
but what it was given.

**Passphrases** are erased when the join is over, whatever way it ended: in the driver, in
the request and in the command the firmware was given.

## Tests

`tests/apple-n1/run-host.sh` runs all of these on the build machine:

- `port`: the registers of the port, the PHY, the DART and the functions, written from
  the references and not from the driver. They take the writes the references make, in
  their order and width, and nothing else; DART mappings and interrupt messages go
  through an independent walk of the tables.
- `radio`: a model of the chip with its own reading of every message. Boot with each
  failure, scans, joins, frames both ways, crashes, some 14,000 mutated messages and
  180,000 malformed elements, under the address and undefined-behaviour sanitizers, and
  20,000 rounds of the repeated calls without an allocation. With `N1_IMAGE` set it takes
  a real image.

`apple-boot/tests/qemu_iboot --real-adt --cmdline 'vinix.qemu_platform=1'` goes through
this Mac's own tree; the addresses found there are those macOS mapped.

## What has not been shown

- That the link trains from what iBoot leaves on a J716c. The bring-up was measured by
  the Aurora project on a J775d and a J714s, where m1n1 had started the machine.
- That the N1 and the port take the messages into memory as ordinary writes.
- That 50 ms without power return an N1 that macOS had running to its ROM; a J716s is
  said to need 250. A warm one is recognised and refused.
- What country the firmware starts in. Until it is told one, it scans the channels of its
  own list. The driver can tell it (`radio.country`); nothing does yet.
- Anything about range, speed, roaming or power. There is no sleep: the radio stays on.

## Sources

- m1n1 of the Aurora project, `src/pcie_t6050.c` (MIT), and Linux of the same project,
  `drivers/pci/controller/pcie-apple.c`, `drivers/iommu/apple-dart.c` and
  `drivers/net/wireless/apple/centauri/` (GPL-2.0-only), as in Omarchy's
  `integration/aurora-7.3`: m1n1 a72754eb92, Linux 830da4ecf29a.
- `asahi_firmware/centauri.py` of Aurora's installer (MIT), for the firmware file.
