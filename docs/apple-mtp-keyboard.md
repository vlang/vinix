# The keyboard of the M5 MacBook Pro

The keyboard of an M5 Pro or Max MacBook Pro (T6050) is not on SPI like the M1's. It
hangs on a coprocessor, the MTP, that has firmware of its own, is behind a DART with an
address filter, and is spoken to over a FIFO. Vinix starts that coprocessor itself:
straight from iBoot there is no boot loader that would have prepared it, as m1n1 does for
Linux.

**It has not run on an M5.** Everything below is tested against a model of the hardware;
the last section says what that cannot show.

## Using it

There is nothing to do. The kernel finds the MTP in iBoot's tree and starts it in a thread
of its own while the machine boots. `vinix.apple_keyboard=0` leaves it alone, and every
other machine does not have one.

It types what the M1's keyboard types: the same decoder makes the bytes
(`apple/spi_keyboard/spicore`), with Caps Lock, Fn and the arrows, key repeat, Cmd chords,
and key events for programs that ask for those. The keys above the numbers are F1 to F12.

The trackpad, its haptics, the light behind the keys and the special functions of the top
row are not driven, and there is no sleep. The trackpad is recognised and never enabled.

## How it is started

| | |
| --- | --- |
| `kernel/apple/mtp/mtpcore/dapf.v` | the address filter of the MTP's DART: which registers the MTP reaches |
| `kernel/apple/mtp/mtpcore/dart.v` | the DART: one stream, 2 MiB of memory, nothing else |
| `kernel/apple/mtp/mtpcore/rtkit.v` | the CPU, and the RTKit session with its firmware |
| `kernel/apple/mtp/mtpcore/fifo.v` | the FIFO, and the frames in it |
| `kernel/apple/mtp/mtpcore/transport.v` | the HID transport: interfaces, commands, reports |
| `kernel/apple/mtp/platform.v` | finds all of that in iBoot's tree |
| `kernel/apple/mtp/mtp.v` | registers, memory, the thread, and what the console asks of it |

1. **The filter.** The tree lists the registers outside of memory that the MTP may reach
   (`dapf-instance-0`); whoever starts it programs them. A filter that is locked already is
   left as it is.
2. **The DART.** All streams are closed and flushed, and the MTP's is given 2 MiB of zeroed
   memory within the window the tree names. A locked DART is left as it is; the MTP then
   has no memory but its SRAM.
3. **The CPU.** The run bit is written, whether or not iBoot had set it, and the firmware is
   told to come up. It says which versions it speaks and which endpoints it has; those
   Linux starts are started, and it is given the buffers it asks for: in its SRAM if it
   names an address there, else of the 2 MiB. Then both sides say that they are on.
4. **The interfaces.** The firmware announces them by name. STM, which knows what machine
   this is, is enabled first and asked for its ID, but not for the serial number. When it
   has answered, or failed to in some way, the keyboard is enabled. If STM is not ready
   after two seconds, the time Linux gives an interface, the keyboard is enabled without
   it. Requests for pins are answered with the error Linux gives for one it does not have.
5. **Typing.** Report 1 of the keyboard goes to the decoder. Everything else that is
   reported is dropped.

Steps 1 to 3 are done by the thread, which may wait. From then on the console's poll does
everything, as for the M1's keyboard: it takes no interrupt, never waits, allocates nothing
and does a bounded amount of work for whatever the MTP sends. Frames that are incomplete or
wrong cost a byte each until the next good one is found, so that a bad one hides none that
come after it.

**Failures.** The MTP is left alone after the first one that it cannot be used after: a
handshake that does not go as it should, a crash, a FIFO that answers with nonsense for a
second or has held a quarter of a megabyte that is no frame. Keys that were down are let go
of, and the machine goes on without a keyboard. A restart is the way back.

**What the MTP says is not trusted.** Every length, index and interface number is checked
before it is used, nothing is written outside of what it belongs in, and it reaches no
memory but what it was given.

## What the screen says

One line per step, each before the next step is taken:

```
mtp: CPU 0x294600000, DART 0x294800000, stream 0, window 0x10000004000, filter 0x294810000 with 9 ranges
mtp: SRAM 0x294c00000, 0xc4000 bytes, FIFO 0x294b34000 of 2048 bytes, interrupts 0x294b14000
mtp: address filter set, 9 ranges
mtp: DART version 0x204 with 4 levels, memory at 0x10000004000
mtp: CPU found with control 0x10, status 0x22
mtp: firmware answers, RTKit version 12, endpoints 0x51f
mtp: endpoint 1 has 0x40000 bytes at 0x10000004000
mtp: firmware up, power 0x20 and 0x20
mtp: interface 1 is the trackpad, HID descriptor of 117 bytes
mtp: interface 2 is the keyboard, HID descriptor of 189 bytes
mtp: interface 3 is STM, HID descriptor of 53 bytes
mtp: STM says vendor 0x5ac, product 0x354, version 0x110
mtp: keyboard enabled
mtp: keyboard ready
mtp: first key report
```

The numbers of the first two lines, of the interfaces and of their descriptors are those of
a J716c's tree; the others are made up. The lines about endpoints are one for each buffer
the firmware asks for, and may come before the one about its answer.

What can be there instead:

| line | meaning |
| --- | --- |
| `device tree: ...` | the tree is not the one expected; nothing was touched |
| `address filter set, ..., locked already` | iBoot locked it; not written |
| `..., which do not all read back` | written, and something else is read |
| `DART locked (...)` | not touched; no memory for the MTP |
| `endpoint N asks for a buffer it cannot have` | not in the SRAM, too large, or there is no memory |
| `STM refuses / does not answer / does not get ready / has no ID` | the keyboard is enabled all the same |
| `interface N asks for pin P, command C` | answered with Linux's error |
| `no keyboard announced yet: B bytes, F frames, D bytes of none` | five seconds after the firmware is up |
| `the keyboard has not said that it is ready` | two seconds after it was enabled; it may type all the same |
| `stopped at STAGE: WHAT (0xREGISTER reads 0xVALUE)` | the end of it, with the CPU and the mailbox on the next line, what came over the FIFO, what the DART refused the MTP if it did, and after a crash what the firmware says about it |

Where there is no register (0x0), the value is the message or the code that it ended with.

## Tests

`tests/apple-mtp/run-host.sh` runs `mtpcore` on the build machine, with the address and
undefined behaviour sanitizers, against a model of the MTP (`tests/apple-mtp/machine`)
written from the references and not from the driver. The model takes the register writes
the references make, in their order and width, and nothing else; it walks the DART's tables
itself, parses every frame, and objects to the trackpad being enabled and to a frame that
is interrupted. What is typed is compared with what the M1's driver makes of the same
reports.

`apple-boot/tests/qemu_iboot --real-adt` takes the kernel through this Mac's own tree. QEMU
has nothing behind the MTP's registers, so the MTP is hidden there by its `role`. With it
unhidden, the addresses found are those macOS mapped and Linux's device tree has. And with
the model compiled into the kernel in place of the registers, the thread started it, STM's
pin was asked for and refused, and what was typed came out of the console.

## What has not been shown

- Anything on the hardware: that the MTP comes up, and that the keyboard types.
- What iBoot leaves the MTP in. Linux's device tree says running; the tree itself marks
  other coprocessors as running and this one only as loaded. Either is dealt with.
- What iBoot leaves in the DART and the filter, and whether it locks them. The filter is
  written while the MTP may be running, as m1n1 does.
- Whether the firmware wants memory at all, and how much. Its buffers may be in its SRAM.
- That a locked DART can be done without. Linux adds its entries to the tables it finds.
- That STM works without its reset pin, as Linux has it on this Mac.
- The other Macs with a T6050. Their trees are not known here, and one that differs is
  refused.

## Sources

Linux of the Aurora project as in Omarchy's `integration/aurora-7.3`:
`drivers/soc/apple/rtkit-helper.c`, `rtkit.c` and `dockchannel.c` (GPL-2.0-only OR MIT),
`drivers/hid/dockchannel-hid/dockchannel-hid.c` (GPL-2.0 OR MIT),
`drivers/iommu/apple-dart.c` and `io-pgtable-dart.c` (GPL-2.0-only), `t6050-max.dtsi` and
`j716c.dts`; and its m1n1: `src/dapf.c`, `src/rtkit.c`, `src/asc.c`,
`src/dockchannel_uart.c` and `proxyclient/m1n1/fw/mtp.py` (MIT).
