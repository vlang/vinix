# Network interface inventory

Run `vinix-admin network interfaces` from a local login or an authenticated SSH
session. The command works under the caller's account and reads the network
namespace visible to that account. It emits one JSON object with `version` 1
and an `interfaces` array ordered by kernel interface index.

Each entry reports the interface `index` and `name`, Linux `link_type`,
`admin_up` and `lower_up` flags, `operstate`, `mtu` in bytes, and
`hardware_address`. The hardware address is populated for Ethernet when the
kernel supplies six address bytes. An empty hardware address, zero MTU, or
`unknown` operational state indicates unavailable or unspecified metadata.
`admin_up` records administrative state. `lower_up` reports `IFF_LOWER_UP`,
which describes the lower layer for a physical link.

An interface can appear before it has an IP address. Its `addresses` array
contains the reported IPv4 and IPv6 addresses, with each entry's `family`,
numeric `address`, `prefix` length, and Linux `scope` and `flags` values.
For link-local IPv6, the enclosing interface supplies the zone. The address
flags can describe tentative or deprecated addresses. Link and address dumps
are taken in sequence. Treat the result as a point-in-time observation and
rerun the command after an interrupted dump or a change in interface identity.

Vinix currently exposes `lo` and, with a supported attached network driver,
`eth0`. The [static IPv4 workflow](managed-ipv4.md) covers configuration on
static `eth0`. Use `vinix-admin network status` for packet and byte counters.

## Routes by interface

Run `vinix-admin network routes` for a version 1 JSON object with an
`interfaces` array. Each entry includes its `index`, `name` and `routes`
array. Links with no published routes have an empty array.

Each route reports `family`, numeric `destination`, `prefix`, `gateway`,
`preferred_source`, `table`, `protocol`, `scope` and `metric`. A default
destination has prefix zero. Missing gateways and preferred sources use
empty strings. The metric defaults to zero when the kernel omits it.
The numbers for table, protocol and scope follow the rtnetlink ABI.

The inventory covers IPv4 and IPv6 unicast destination routes with one output
interface. Source-specific routes, multipath and next-hop objects have
separate routing semantics and are omitted. The current Vinix kernel
publishes connected IPv4 routes and optional default gateways on
configured Ethernet. Use `vinix-admin network interfaces` to see both
IPv4 and IPv6 addresses.

The command compares link identities before and after reading the route
dump. If a link changes identity or a route references an unknown link,
rerun the command. Treat successful output as an observation of the
kernel's published routes.

## Verification

The production CLI fixture exercises both loopback addresses, an attached
interface with IPv6 and no IPv4, and an attached interface with a static IPv4
address. It checks empty route arrays for loopback and unconfigured links,
and validates the default and connected routes on configured Ethernet.
Every scenario invokes the installed `vinix-admin` and `vinix-system` entry
points as UID 1000. Native fixtures also check IPv6 route decoding and
refusal of malformed attributes and mismatched link identities.

```sh
v -cc clang test tools/accounts/networkinterfaces
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/network-interface-inventory/run.v \
    --arch aarch64 --kernel /path/to/vinix-aarch64 --state-dir /path/to/state/arm
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/network-interface-inventory/run.v \
    --arch x86_64 --kernel /path/to/vinix-x86_64 --state-dir /path/to/state/x86
```

### QEMU qualification

Source `76ac81aa5c33c5d8a0280137e7384a8b738913c8` passed the native decoder
tests and all three guest scenarios on each architecture. QEMU 11.1.3 used
HVF with virtio-net on AArch64 and TCG with e1000 on x86-64. Each guest
qualified the identity, state and address data through the installed CLI as
UID 1000 and verified that the command rejects an extra argument.

The retained workspace `~/.local/state/vinix/section18-interface-inventory.STw6Vz`
contains the test binaries, boot media, serial traces, pinned kernels and
the exact admin dispatch source used during the run. The sibling
`section18-interface-inventory.STw6Vz.inventory.json` was recorded and
independently checked against the complete workspace. Its SHA-256 is
`a408362665d4c7080a38a94a91e98f39577d5f3123e04ab391278a19b37be92c`.

### Route inventory qualification

Revision `0aa184f39` passed the native decoder and admin dispatch tests,
plus three QEMU scenarios on each architecture. The guests invoked the
installed commands as UID 1000. Configured Ethernet reported the connected
`10.0.2.0/28` route and default gateway `10.0.2.3`. Loopback and
unconfigured Ethernet stayed visible with empty route arrays. Native
fixtures checked IPv6 decoding and excluded routes with unsupported
next-hop attributes.

The retained workspace `~/.local/state/vinix/section18-routes.TJx5hp`
contains source, binary and kernel pins, boot media and serial output.
The independently checked sibling inventory has SHA-256
`8015117b4ef091b883296db746c276a51b5ed1811c3b6988a6ca3b6d50fb302f`.
