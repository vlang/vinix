# Managed DNS resolver profiles

The default profile follows the nameservers learned from DHCP, followed by any
eligible fallback servers from the boot argument `vinix.nameservers`.
Administrators can select a static profile with one to three numeric IPv4 or
IPv6 addresses, in order. The profile changes system name lookup. DHCP still
manages the interface address and routes.

## Inspect and apply

```sh
vinix-admin network dns
vinix-admin network dns-review-static 192.0.2.53,2001:db8::53
vinix-admin network dns-apply-static FINGERPRINT 192.0.2.53,2001:db8::53
vinix-admin network dns-review-dhcp
vinix-admin network dns-apply-dhcp FINGERPRINT
```

Wait for the kernel to publish the DHCP resolver at least once on the installed
system. Use the `fingerprint` from the corresponding review. Any account can
inspect and review. Apply requires administrator authorization and records the
action name, actor, and result in the authentication log.

A static review binds the current resolver file and the exact normalized
address list. If the current file changes, review the operation again. A DHCP
review selects the live DHCP source and displays that source's current list.
The source's addresses can change as leases change, including between review
and apply. With no fresh lease, the DHCP source retains its last published list.

The profile is a root-owned regular `/etc/resolv.conf` file. Vinix replaces
the file atomically, leaving the system resolver's existing pathname and file
permissions available to applications. A restored DHCP profile shares the
current publisher's inode, so later updates reach the normal resolver path.
On an installed, writable root, a static profile survives reboot and takes
precedence over subsequent DHCP publication. The resolver controls accept
root-owned regular files in the Vinix-generated format with mode `0644`.
Keep `/etc/resolv.conf` with machine configuration when replacing the root
volume. Clients with their own resolvers or DNS caches can refresh on their own
schedule.

## Qualification

```sh
v -path '@vlib|@vmodules|tools/accounts' test tools/accounts/networkdns
tests/accounts/run --arch aarch64 --kernel /path/to/vinix --scenario managed-dns
```

Use `--arch x86_64` with the matching kernel for x86-64. The guest checks
that DHCP preserves an existing static profile, authorization and stale-review
refusal, and restoration of the live DHCP configuration. An ordinary account
reads `/etc/resolv.conf` under the `dns` promise, then queries a loopback test
resolver through musl with `inet` and `dns`. The wire query uses `inet` because
musl binds an IPv4 UDP socket before sending the query. The guest preseeds the
static file before DHCP publication to exercise the preservation path.
