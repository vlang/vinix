# Review and deploy packages across Vinix hosts

Run `vinix-fleet` on a macOS or Linux administration workstation. It collects
separate Vinix package proposals for explicitly named hosts and applies a
reviewed proposal on one host per command. It uses the package service's
additions mode, which preserves unrelated installed application roots. Use
the existing single-host deployment commands to review removals.
[Package policy and deployment](application-distribution.md#offline-and-organization-deployment)

Build the host tool from the Vinix checkout.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts' -o /tmp/vinix-fleet tools/fleet
```

## Prepare the inventory and lock

Use an inventory with up to 64 hosts and exactly six tab-separated fields per
row. Blank lines and lines starting with `#` are allowed. Keep this inventory
under the administrator's control.

| Field | Value |
| --- | --- |
| Name | A distinct lowercase alias starting with a letter |
| Address | DNS name or IPv4 address |
| Port | SSH port from 1 through 65535 |
| Account | The named Vinix administrator login |
| Host key | The middle Base64 field of the server's `ssh-ed25519` public key |
| Lock path | Absolute path to the remote deployment lock using letters, digits, slash, dot, hyphen or underscore |

Obtain each host's public key and verify its SHA-256 fingerprint through a
trusted channel. Use distinct endpoints and server keys. Each connection uses
its pinned key, strict host-key checking,
and the normal SSH agent or default public-key identity files. The tool uses
a direct SSH connection with configuration files, forwarding, and cached
connections disabled. [OpenSSH client configuration](https://man.openbsd.org/ssh_config)

Generate a nonempty format-2 deployment lock for one architecture with
`vinix-package deployment-lock`. Stage the exact lock bytes at each selected
host's configured path using the organization's SFTP workflow. The tool passes
the local file's SHA-256 to Vinix during review, apply, and audit. Hosts with
a different copy fail the package service's digest check.
[Remote organization administration](remote-organization.md#remotely-administer-packages)

## Review and apply

Review up to eight explicit aliases at a time.

```sh
/tmp/vinix-fleet review inventory.tsv editor-lock.json nightly-review lab-one lab-two
/tmp/vinix-fleet inspect nightly-review
```

`review` saves a new owner-only receipt directory after every selected host
has returned a valid proposal. `inspect` works offline and prints the receipt
digest, lock digest, host pins and complete package review for each host. Read
the package actions, versions, permissions and disk requirements in each
proposal before applying it.

Pass the approved receipt digest from `inspect` and choose one reviewed host.
The current inventory entry must match the review. An address, port, login,
key or lock path change requires a new review. Use an interactive terminal for the
remote package client's normal administrator password prompt.

```sh
/tmp/vinix-fleet apply inventory.tsv nightly-review "$approved_receipt_sha256" lab-one
```

The remote package service verifies the original fingerprint against current
state, publisher trust, policy and the digest-pinned lock before making changes.
Each host has its own result. After an interrupted connection or an uncertain
result, audit that host before deciding whether another operation is needed.
The same receipt can be used for another reviewed host while its proposal
remains current.

```sh
/tmp/vinix-fleet audit inventory.tsv nightly-review "$approved_receipt_sha256" lab-one lab-two
```

Audit reports metadata coverage per host and keeps checking the other named
hosts if one is unavailable. Exit status 0 means all selected hosts match,
3 means at least one differs, and 1 means a request failed or an audit was
unavailable. Audit checks installed metadata. Use the package service's health
command to verify payload integrity.

## Verification

The local fixture drives the compiled fleet command with a controlled SSH
stand-in and a real pseudo-terminal for apply. It checks host pins and every
remote argument, and runs the installed OpenSSH client in `-G` mode to evaluate
the generated options without connecting. It covers wrong review modes,
invalid inventory entries, atomic publication after all reviews, changed pins,
receipt mismatch, apply refusal outside a terminal, lost completion, and
per-host audit results.

```sh
v -cc cc -path '@vlib|@vmodules|.' -o /tmp/fleet-fixture tests/fleet/run.c.v
/tmp/fleet-fixture /tmp/vinix-fleet /path/to/new-fixture-state
```

The macOS fixture passed with the fleet changes applied to `021832359`.
The host tool also linked as a static x86-64 Linux executable. The retained
workspace `~/.local/state/vinix/section18-fleet-qualified` contains the
tested source patch, binaries, command log and compiler output. Its verified
adjacent inventory SHA-256 is
`531c020e1b56e294ddf0f75b022bdd82e95304dbd79ae75fc5c9d77883d82e72`.
