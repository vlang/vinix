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

## Verification

The production CLI fixture exercises both loopback addresses, an attached
interface with IPv6 and no IPv4, and an attached interface with a static IPv4
address. Every scenario invokes the installed `vinix-admin` and `vinix-system`
entry points as UID 1000.

```sh
v -cc clang test tools/accounts/networkinterfaces
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/network-interface-inventory/run.v \
    --arch aarch64 --kernel /path/to/vinix-aarch64 --state-dir /path/to/state/arm
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/network-interface-inventory/run.v \
    --arch x86_64 --kernel /path/to/vinix-x86_64 --state-dir /path/to/state/x86
```
