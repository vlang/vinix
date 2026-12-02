# USB Ethernet

The PCI xHCI driver can use a CDC Ethernet Control Model adapter plugged
directly into a root port at boot. Vinix exposes it as `eth0` when the
network stack is free. DHCP waits for the adapter's carrier notification.
Removing the USB adapter removes the interface. Detecting a newly plugged
adapter or an adapter behind a hub requires more xHCI support.

The M1 MacBook Air (MacBookAir10,1) uses two Apple T8103 DesignWare USB
controllers. Booting Vinix on that machine still requires platform xHCI
support for USB-C host role, PHY and power setup, and DART DMA mappings
before it can use this Ethernet driver. The Mac mini and iMac onboard
Ethernet ports use a separate PCIe path.
[T8103 device tree](https://github.com/torvalds/linux/blob/master/arch/arm64/boot/dts/apple/t8103.dtsi),
[Asahi M1 platform support](https://asahilinux.org/docs/platform/feature-support/m1/).

Both kernel architectures built from revision
`59f74b13d52bbbc75e41c4f9eb82c19cea21a353` with the retained
`usb-ethernet.patch`. QEMU 11.1.3 passed `usb-ethernet` and `usb-input`
on AArch64 and x86-64. The Ethernet scenario completed DHCP, TFTP in both
directions, the zero-length USB transfer required by a packet-aligned
frame, and interface removal after QEMU disconnected the adapter.
The binaries and logs are in
`/Users/alex/code/vinix-artifacts/network-ethernet-20261202`.
The `usb-ethernet-SHA256SUMS` manifest has SHA-256
`4f17fc18cd145ba7e5e846339e035749559f5546ebc0e481cf697d3a5142f27b`.

```sh
tests/hardware-platform/run --arch aarch64 --kernel /path/to/vinix --scenario usb-ethernet
```
