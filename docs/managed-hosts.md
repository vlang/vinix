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

These mappings affect name lookup only. Set the upstream resolver independently
through [managed DNS profiles](managed-dns.md).

## Qualification

The host profile tests and static builds passed on 2026-12-01. The
`managed-hosts` account scenario from `f79425baf87e16a4c79de8eb6eacabdb0972cba6`
passed in both QEMU guests using the section 18 account harness registration.
It checked ordinary-account review and denial, refusal of direct writes and
stale reviews, administrator approval, libc resolution, removal, and audit
attribution. The guest tests used the locally retained section 17 SSH kernels.

The complete execution bundles and their sibling `.workspace-sha256.json`
receipts are under `~/.local/state/vinix`. The inventory check covered the
retained files, modes and link targets.

| Guest | Bundle | Inventory SHA-256 |
| --- | --- | --- |
| aarch64 | `section18-managed-hosts-arm64` | `b1a8fa184d53eb0008abf89527ee0b0e3b1da4d5946aad640d1d93d16f53ec80` |
| x86_64 | `section18-managed-hosts-amd64` | `edb6c154c20c01102d7e959791ddd75ff07c432dd73740ce0f1907f5587e4cf9` |
