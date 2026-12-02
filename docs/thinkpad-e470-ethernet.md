# ThinkPad E470 Ethernet

Lenovo's [E470 specifications](https://psrefstuff.lenovo.com/syspool/Sys/PDF/ThinkPad/ThinkPad_E470/ThinkPad_E470_Spec.PDF)
list a Realtek R8111GUS Gigabit Ethernet adapter. Previously the x86 kernel
only registered the Intel e1000 driver, so this Realtek device never attached
to the network stack and `ip link` showed only `lo`. DHCP and Settings
cannot configure an interface that has no driver.

`kernel/dev/rtl8169` now registers PCI `10ec:8168`, verifies the silicon XID
in TxConfig, and drives RTL8168G/8111G (XID 0x4c0) and RTL8168GU/8111GU
(XID 0x509). Other revisions are reported and left unbound. Startup leaves
the firmware's out-of-band receiver, resets the MAC, programs EPHY/PHY
settings, applies bundled Realtek microcode, and starts autonegotiation.
ASPM and EEE are disabled. The polled RX/TX rings use the device's DMA
domain; software checksums and a 1500-byte MTU are used. The stack currently
supports one physical interface. The expected userspace interface is `eth0`.
DHCP waits for physical carrier rather than starting during autonegotiation.
Carrier appearing starts discovery immediately or revalidates an existing
lease. Disconnect/resume events reach lwIP, and `ip link` reports actual carrier.
The driver prefers a valid permanent MAC address from EXGMAC. If either
word times out or the resulting address is invalid, the driver checks MAC0.

Boot the new kernel, with the Ethernet cable connected, then run:

```sh
cat /proc/net/dev
ip link
ip addr
grep rtl8169 /proc/bootlog
```

`/proc/net/dev` and Settings list `eth0` as soon as it attaches, before it
has IPv4. The taskbar's `acquiring an address` status means the interface
has carrier and is still missing IPv4.

`/proc/bootlog` retains the latest 256 KiB of kernel console output,
including driver messages, even while the desktop owns the framebuffer.
It is readable without Settings or the session broker. Each open gets a
consistent snapshot; reopening shows newer messages. It is a text snapshot,
not the Linux streaming `/proc/kmsg` interface. To keep a copy:

```sh
cat /proc/bootlog > /tmp/ethernet-boot.log
```

Look for `rtl8169: PCI ...`, its TxConfig/MAC version, station address and
`DHCP requested`, or `waiting for carrier before DHCP`. A failed startup names
reset, OOB FIFO, EPHY/ERI or PHY/firmware setup. `link down` can be normal while
autonegotiation runs;
later link changes are logged. No `rtl8169:` line means no matching PCI
device was offered, or another physical network interface already owns the
stack. PCI devices and binding status are also available under
`/sys/bus/pci/devices` and `/sys/bus/pci/drivers/rtl8169`.

With carrier and until a lease is installed, every five seconds an
`awaiting DHCP` line reports PHY and command registers, interrupt errors,
TX queued/completed/pending counts and RX accepted/dropped counts. A second
line reports the DHCP state, generated DISCOVER and REQUEST counts, and
messages with the broadcast reply flag. The receive counters cover complete,
untagged IPv4 DHCP replies before lwIP validates them. OFFER, ACK and NAK
counts require the current transaction ID and MAC address. The `other-client`
count includes replies for older transactions.

After two unanswered DISCOVER attempts, the Realtek path asks the server to
broadcast the reply. If a server offers an address, the selecting REQUEST
keeps that preference. lwIP still validates replies and checks the address
before assignment. [RFC 2131 reply delivery](https://www.rfc-editor.org/rfc/rfc2131.html#section-4.1)

On the E470, the port negotiated carrier and completed 13 TX descriptors
while receiving 36 frames with zero driver drops. IPv4 was still pending.
Those totals measure driver activity. The DHCP-specific counters distinguish
an unanswered DISCOVER from a matching reply that reaches the driver while
the client is still selecting or requesting. Run this command after plugging
in the cable to see the latest samples.

```sh
grep 'rtl8169: DHCP state' /proc/bootlog | tail -3
```

Without carrier, the driver reports `waiting for carrier before DHCP` rather
than acquisition counters. The desktop checks `SIOCGIFFLAGS` (`IFF_RUNNING`)
before querying the address: a present adapter without a link displays
`Ethernet: disconnected`; `acquiring an address` requires a link. An old lease
does not make an unplugged adapter appear connected. This tray change needs
the updated `vinix-desktop` executable as well as the carrier-aware kernel.
The desktop `network_status` regression checks no-cable startup, acquisition,
lease/unplug transitions, hidden stale addresses, English/Russian text and
the host's native interface-flags ioctl ABI.

Validation: the V register fixture exercises both supported revisions and
the actual bundled firmware, RX/TX ring wrap, rejected RX frames, short-frame
padding, distinct CPU/DMA addresses, allocation failure, indirect-access
timeouts, suspend/resume/reset, failed stack attachment and removal. It also
checks delayed carrier, immediate DHCP output on carrier, reconnect/resume,
bus mastering before RX/TX enable, retained C+ normal-mode bits, and MAC0
fallback when EXGMAC returns invalid data or fails one of the two reads. The
bootlog fixture checks wraparound and snapshot ownership. Both kernel
architectures build. QEMU bootlog and e1000 binding tests pass on both
architectures; the x86 Intel IOMMU test passes with real packet exchange.
An opt-in kernel selftest drives real lwIP through the production attach and
carrier API. It captures the Realtek DHCP retry packets, feeds a matching
broadcast OFFER through Ethernet input, and checks the flag on the selecting
REQUEST. The `net-carrier` QEMU scenario verifies that test, then obtains a
lease and exchanges a TFTP packet through e1000. Adapter discovery and
carrier were verified on an E470. DHCP still needs a physical retest.

```sh
v run tests/rtl8169/run.v
v run tests/kernel-bootlog/run.v
tests/hardware-platform/run --arch x86_64 --kernel /path/to/vinix --scenario bootlog
```

For `--scenario net-carrier`, build a separate test kernel with
`VFLAGS='-exclude @vlib/builtin/float.c.v -d net_carrier_selftest'`.

The MAC fallback passed the register fixture and the x86-64 kernel build
and carrier scenario. The build used revision `59f74b13d52bbbc75e41c4f9eb82c19cea21a353`
with the retained USB Ethernet and MAC fallback patches. Evidence is under
`/Users/alex/code/vinix-artifacts/network-ethernet-20261202`. The
`realtek-station-SHA256SUMS` manifest has SHA-256
`8ba7aaa09b1d0974ccca0bfbed53b38d9d21f173aaa5c8cd7d87e5b6006d6b57`.

The `network-interfaces` QEMU test reproduced the empty netlink peek on
the earlier kernel and passed on revision `745e38a7f248e643cdd53dce2d93b832411346bd`
with the retained interface-list patch. The Settings regression passed
with an addressless interface. Builds and logs are under
`/Users/alex/code/vinix-artifacts/e470-interface-list-20261202`. Its
`SHA256SUMS` manifest has SHA-256
`82fcc9b63ea63f267d49adaa810976a78aabeccefca580e349bbdfc5786db447`.

The broadcast retry passed the Realtek register fixture, the network ARP
regression, and QEMU `net-carrier`. The regular x86-64 kernel passed
`network-interfaces`, and the AArch64 kernel passed `usb-ethernet`.
Both kernels were built from `ae4c10fbbb33b10f3a1cfb01be6f8cc6e240d908` with
the retained DHCP patch. Builds, logs and the laptop photos are under
`/Users/alex/code/vinix-artifacts/e470-dhcp-retry-20261202`. Its `SHA256SUMS`
manifest has SHA-256
`fa879dca4b63468218c2a133ba3bd3d842ff429585d7734102c28587c0718a16`.

## Unmodified Linux driver experiment

Vinix's Linux syscall ABI serves userspace. Its separate LinuxKPI layer
provides selected Linux kernel interfaces to imported C sources. The latter
still needs the network device, packet buffer, NAPI, MDIO and PHY services
used by Linux's `r8169`.

```sh
build-support/run-v-tool.sh tests/linuxkpi/upstream_source.v fetch
build-support/run-v-tool.sh tests/linuxkpi/audit_r8169.v
```

The audit tries to compile the three original `r8169` units and the separate Realtek
PHY driver from the repository's pinned Linux 6.6.157 archive. It checks the
source bytes, prints the retained log directory and reports the first error
for each unit. With Clang 23.1.5, the firmware helper compiled. The MAC
driver hit missing credentials in the LinuxKPI task type. The PHY sources
hit missing IPC type definitions. The native V RTL8168G/GU driver is the
current path for the E470, and its register fixture passed.

The audit ran on revision `23101fb56087b17a0f2cd8013dab2c82ab308e1d` with
the audit script added. Its compiler inputs and logs are in
`/Users/alex/code/vinix-artifacts/network-ethernet-20261202/vinix-r8169-audit-lSqoaq`.
The adjacent `r8169-SHA256SUMS` has SHA-256
`8672f5342a669e22e92a1982ccca42e2c85f4fb0b8e458cb90faf5af8fc32348`.
