# Managed hostname mappings

Use managed mappings to give Vinix applications stable names for internal
services. The mappings are stored in a delineated section of `/etc/hosts`.
Network clients that use the system resolver see new mappings on their next
lookup. A client with its own DNS implementation or cache may keep its previous
answer until refresh.

## Inspect and change a mapping

```sh
vinix-admin network hosts
vinix-admin network hosts-review-set build.corp.example 192.0.2.20
vinix-admin network hosts-apply-set FINGERPRINT build.corp.example 192.0.2.20
vinix-admin network hosts-review-remove build.corp.example
vinix-admin network hosts-apply-remove FINGERPRINT build.corp.example
```

Copy `FINGERPRINT` from the corresponding review. Each review displays the
normalized hostname and the previous and proposed addresses. Use a dotted
IPv4 address or numeric IPv6 address. The managed section supports one
address per hostname and up to 64 names. A name already present as a local
mapping or alias in another part of `/etc/hosts` must be handled there.

Any account can inspect or review. Applying a change through `vinix-admin`
requires an administrator password, or an existing root session. Vinix records
the action, caller and exit status in the authentication log. The fingerprint
covers the complete starting file and the proposed result. If another writer
changes the file before application, review the operation again.

The privileged action publishes the new file with an atomic rename. An existing
`/etc/hosts` must be a root-owned regular file with mode `0644`. Removing the
last map removes the managed section. The mappings survive a reboot on an
installed, persistent root filesystem. Preserve the file with other machine
configuration when replacing the root volume.

DHCP continues to manage interface addresses, routes and DNS servers. These
mappings affect name lookup only.
