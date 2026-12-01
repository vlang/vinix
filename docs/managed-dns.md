# Managed DNS resolver profiles

The default profile follows the nameservers learned from DHCP, followed by any
eligible fallback servers from the boot argument `vinix.nameservers`.
Administrators can select a static profile with one to three numeric IPv4 or
IPv6 addresses, in order. The profile changes system name lookup. Address and
route configuration follows the selected boot entry. The default entry uses
DHCP. [Managed IPv4 boot profiles](managed-ipv4.md)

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

Revision `7af35debc` passed the managed DNS fixture on AArch64 HVF and x86-64
TCG. Four native V test files passed, covering the resolver store, managed
hosts, CLI dispatch and named authorization actions. The guest used an
initramfs and a loopback IPv4 resolver.

The build inputs, kernels, generated C, guest workspaces and logs are in
`~/.local/state/vinix/section18-managed-dns-final`. The runner used
`--failures-only` for boot-media retention. Its verified sibling
`.inventory.json` has SHA-256
`2e33389e8334a786fe9e3d26dde127e6835bcf94985931abfc071472f695bb04`.

### Installed-root reboots

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/managed-dns-reboot/run.v \
    --arch aarch64 --kernel /path/to/vinix --state-dir /path/to/empty-state
```

Use `--arch x86_64` with the matching kernel for x86-64. The controller attaches
a new sparse disk to QEMU. Vinix provisions a VJFS system on the disk and
uses it as the writable root for all three boots. The test media supplies the
kernel and boot options. A different fallback address on each boot establishes
that the DHCP publisher wrote fresh state to the installed root.

An ordinary administrator applies a reviewed static resolver and powers off.
On the second boot, the fixture checks the original static bytes and inode
after fresh DHCP publication, then applies a reviewed return to DHCP. A third
boot checks that the active resolver still shares the live DHCP source inode
and that both authorization log records survived. This fixture uses QEMU's
IPv4 DHCP server. Physical IPv6 qualification remains open.

Fixture revision `dfeda1ab0` passed on AArch64 HVF and x86-64 TCG with the
retained managed DNS kernels. Each run ended with three guest-initiated
shutdowns and the on-disk VJFS signature. All 14 V test files in the
hardware-platform host harness passed.

The complete workspaces, including both sparse system disks, are archived
under `~/.local/state/vinix/section18-managed-dns-installed-reboot`. Both
archives passed comparison against their original workspaces. The verified
sibling `.inventory.json` has SHA-256
`322a8fd8c2f51f0ac1b2183f8d8cef763fc8fe39b3ef1d5258b02dad41086a6f`.
