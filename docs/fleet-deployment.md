# Review and deploy packages across Vinix hosts

Run `vinix-fleet` on a macOS or Linux administration workstation. It collects
separate Vinix package proposals for explicitly named hosts and applies
reviewed proposals individually or across one approved receipt. It uses the
package service's additions mode, which preserves unrelated installed
application roots. Use the existing single-host deployment commands to review
removals.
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

### Compare two fleet proposals

Pass each proposal's receipt digest from `inspect` and the original deployment
lock. `compare-reviews` runs offline and verifies the saved proposals cover
the same architecture, lock, requested roots and complete pinned host rows.
Every locked package must have its expected version in each proposal. Host
selection order may differ between the captures.

```sh
/tmp/vinix-fleet compare-reviews previous-review "$previous_receipt_sha256" \
    current-review "$current_receipt_sha256" editor-lock.json
```

The version 1 JSON shows each host's recorded generation and review
fingerprint on both sides. Its `changes` list compares package actions, target
and installed versions, and target and installed permission declarations.
Permission order is ignored. The `installed_permissions_known` flag records
whether the proposal included the active permission declarations. Host and
package rows are ordered by alias and package ID.

`added` and `omitted` mean a row appeared or disappeared between proposals.
The JSON includes only the available side for those rows. `changed` includes
both versions of a row whose compared fields differ. Exit status 0 means the
compared rows are equivalent, 3 means at least one differs, and 1 means
verification failed. A failed verification emits no comparison. Use `inspect`
to read the complete proposals.

### Apply the full reviewed set

Use `apply-all` to apply the proposals for every host in one approved receipt.
The command verifies the receipt digest and every reviewed inventory entry
before opening an SSH connection. It visits up to eight reviewed hosts in
ascending alias order. Each connection uses that host's pinned SSH key and
asks for its own Vinix administrator approval in the terminal.

```sh
/tmp/vinix-fleet apply-all inventory.tsv nightly-review "$approved_receipt_sha256"
```

The rollout stops when a host's apply result cannot be confirmed. The summary
lists every reviewed alias as `confirmed`, `unconfirmed`, or `skipped`.
Exit status 0 means every host confirmed. Exit status 1 indicates a failed
preflight check or an unconfirmed apply. Confirmed hosts keep their additions
if a later host fails. Audit the attempted hosts after an interruption and
review the current state before issuing another rollout.

### Check coverage

```sh
/tmp/vinix-fleet audit inventory.tsv nightly-review "$approved_receipt_sha256" lab-one lab-two
```

Audit reports metadata coverage per host and keeps checking the other named
hosts if one is unavailable. Exit status 0 means all selected hosts match,
3 means at least one differs, and 1 means a request failed or an audit was
unavailable. Audit checks installed metadata. Use the package service's health
command to verify payload integrity.

### Check every reviewed host as JSON

```sh
/tmp/vinix-fleet audit-all inventory.tsv nightly-review "$approved_receipt_sha256" editor-lock.json
```

`audit-all` checks the approved review digest, the local deployment lock and
every reviewed inventory row before it connects. It visits only the reviewed
hosts in alias order. Each reply must cover the complete locked package set,
including dependencies. The command keeps checking after a failed request
or incomplete reply.

Standard output is one format-1 JSON object with `architecture`,
`review_sha256`, `lock_sha256` and a `hosts` array. Each entry contains a
`host` alias and its `status`, which is `match`, `drift` or `unavailable`.
The command reports individual request errors on standard error. Exit status
0 means every host matched, 3 means all reports were verified and at least
one host differed, and 1 means a report was unavailable or input validation
failed. An input validation error stops the command before it emits JSON.

### Save package coverage for later inspection

Keep the exact deployment lock used for review. `audit-save` verifies the
approved review digest, the selected inventory rows, and the local lock bytes
before contacting SSH. It checks that each host returns one row per locked
package with the expected version, including dependencies. A complete result
is saved to a new private directory even when it records drift. An unavailable
host or incomplete report prevents publication.

```sh
/tmp/vinix-fleet audit-save inventory.tsv nightly-review "$approved_receipt_sha256" \
    editor-lock.json nightly-coverage lab-one lab-two
/tmp/vinix-fleet inspect-audit nightly-coverage editor-lock.json "$audit_sha256"
```

Use `audit-save-all` after a rollout to save coverage for the whole approved
review. It checks every reviewed host against the current inventory before
connecting, then visits those hosts in ascending alias order. Additional hosts
in the inventory are outside the review. A missing or changed reviewed entry
stops the command before the first connection.

```sh
/tmp/vinix-fleet audit-save-all inventory.tsv nightly-review "$approved_receipt_sha256" \
    editor-lock.json nightly-full-coverage
```

Save `audit_sha256` from the coverage command alongside the reviewed digest.
`inspect-audit` works offline. It checks the lock and every row again, then
prints the audit and review digests, the pinned hosts, and their complete
reports. Supply the saved audit digest to detect edits. The optional digest
can be omitted to see the digest of a structurally valid record.

These commands return 0 for a complete match, 3 for complete coverage with
drift, and 1 on failure. The recorded generations and package rows describe
installed metadata at the time each host was checked.

### Compare two saved coverage reports

Pass the two audit digests recorded when saving coverage and the original
deployment lock. `compare-audit` runs offline. It requires both reports to
cover the same architecture, lock, approved fleet review and complete set of
pinned host entries. Host selection order may differ between the two captures.

```sh
/tmp/vinix-fleet compare-audit previous-coverage "$previous_audit_sha256" \
    current-coverage "$current_audit_sha256" editor-lock.json
```

The command prints version 1 JSON ordered by host alias and package ID. Each
host reports both recorded generations, both coverage results, and the changed
package rows. `resolved` means a drifted row now matches, `introduced` means a
matching row now differs, and `changed` means a remaining drift record differs.
Each change includes the expected version, recorded installed versions and
metadata fields that differed from the lock. A host with unchanged package rows has
an empty `changes` array. Exit status 0 means the current report matches on
every host, 3 means the current report contains drift, and 1 means verification
failed. Verification failure produces no comparison on stdout.

## Verification

The local fixture drives the compiled fleet command with a controlled SSH
stand-in and a real pseudo-terminal for apply. It checks host pins and every
remote argument, and runs the installed OpenSSH client in `-G` mode to evaluate
the generated options without connecting. It covers wrong review modes,
invalid inventory entries, atomic publication after all reviews, changed pins,
receipt mismatch, apply refusal outside a terminal, lost completion, and
per-host audit results. The saved audit checks also cover omitted dependencies,
wrong expected versions, tampered records, and refusal to publish after a later
host fails. Full coverage checks verify reviewed aliases in order, refusal of a
missing or changed reviewed inventory entry before SSH, all package rows, and
publication for both complete match and drift outcomes. Rollout checks cover
alias ordering, terminal approval, receipt and inventory preflight, an
unreviewed inventory entry and stop on the first unconfirmed host. Proposal
comparison checks use a path without SSH and verify exact approval, package
changes and deterministic output.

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

### Packaged OpenSSH in QEMU

The guest fixture boots two disposable targets on one hypervisor, each with
its own package state, Ed25519 host key, and loopback-only SSH endpoint. The
host uses its OpenSSH client and an isolated agent holding a temporary login
key. The guests run the packaged OpenSSH and PAM stack and the production
account, package, and authentication tools.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts|tests/hardware-platform' \
    -o /tmp/vinix-fleet-guest tests/fleet/guest-qualification
/tmp/vinix-fleet-guest aarch64 /path/to/kernel /path/to/network-root \
    /tmp/vinix-fleet /path/to/new-state 23481 23482
```

Use an architecture-matched packaged network root containing BusyBox, the
musl loader, the PAM-enabled OpenSSH server and its session binary, and the
Vinix SSH PAM configuration and modules. The guest toolchain and QEMU
inputs follow the hardware test configuration. Choose two unused unprivileged
TCP ports. [Hardware test setup](../tests/hardware-platform/README.md) · [Packaged SSH fixture](../tests/network/README.md)

The fixture generates a signed local repository and installs an unrelated
baseline package on both guests. It creates a format-2 lock with `vinix-package`
on the first guest and uses SFTP to stage the exact bytes on both. It checks that
a substituted SSH pin, a wrong administrator password and changed staged lock
bytes each fail. It compares individual audit results before and after applying
the reviews through a host PTY. Each guest verifies the installed payloads, the
preserved baseline package, and the privileged action's audit attribution.

Revision `32cf2c956` passed with two AArch64 HVF guests and two x86-64 TCG
guests under QEMU 11.1.3. The first authorized apply produced one matched host
and one drifted host. The second produced two matches. The local stand-in
fixture also passed. The QEMU tests used local repositories and one
hypervisor. Production network and fleet rollout remain open.

The workspaces, source patch, build and serial logs, and kernel hashes are
retained under `~/.local/state/vinix/section18-fleet-guest-final`. Both
compressed workspace archives matched their complete input trees. The verified
adjacent `.inventory.json` has SHA-256
`cbf24546e43e1c88d0c7aea9d208048a4d6e598ecf9eaeccdf5598861c480aca`.

### Saved fleet coverage verification

Revision `80bdeeae5` passed with two AArch64 HVF guests and two x86-64 TCG
guests under QEMU 11.1.3. Each run saved and inspected coverage before apply,
after applying to one host, and after applying to both. Every report covered
the requested package and its locked dependency. A changed lock on the second
host prevented publication after the first host replied. Each guest verified
the installed dependency and the unrelated baseline package.

The stand-in fixture passed the local lock, omission, version, overwrite,
and digest checks. Three native SSH-directory test files passed, and the
fleet CLI linked as a static Linux executable for both architectures.

The source patch, binaries, guest logs, and saved reports are retained in
`~/.local/state/vinix/section18-fleet-audit.Tf7fVa`. Its verified sibling
`.inventory.json` has SHA-256
`396b8262188a55f24f349ada1bc09623f859717f591ab1853aba1f55c25c6b8c`.

### Offline audit comparison verification

Revision `abb9f01b2` compared the saved AArch64 and x86-64 OpenSSH audits
with SSH unavailable. Comparison after the first apply reported that both
locked packages on the first host now matched and returned 3. Comparison
after the second apply resolved both rows on the second host and returned 0.
Comparing the final capture to the baseline reported all four missing rows as
introduced drift. Each comparison preserved the recorded generations.

The local fixture checked deterministic host ordering, unchanged drift,
metadata-only changes, and refusal of missing or stale audit pins, changed
review or lock digests, a changed host key, a different host set and an
omitted dependency. The CLI linked as a static Linux binary for both
architectures.

The build logs, source patch, input receipts and replay results are retained
in `~/.local/state/vinix/section18-fleet-compare.NFVgb4`. Its verified sibling
`.inventory.json` has SHA-256
`010adfdc15b4613a85d50ada01864e62b2769a8e28d8fb467090526a369c20f5`.

### Ordered rollout verification

Revision `6d54d381c` passed a local PTY fixture and two packaged OpenSSH
rollouts under QEMU 11.1.3, one on AArch64 HVF and one on x86-64 TCG. A
rejected first password left the second guest skipped. A changed deployment
lock on the second guest stopped a later rollout after the first guest
confirmed. The audit then showed one match and one missing deployment. After
restoring the lock and approving a new review, both guests confirmed. Each
guest verified the requested package, its locked dependency, the unrelated
baseline package and the administrator audit for UID 1000.

The local fixture also checked ordering with reversed receipt and inventory
rows, an additional unreviewed alias, and refusal of a missing or changed
later inventory entry before the first SSH call. The CLI linked statically
for both Linux architectures. The guest pairs used loopback on one
hypervisor. Physical fleet qualification remains open.

The source patch, binaries, command transcripts and guest workspaces are
retained in `~/.local/state/vinix/section18-fleet-rollout.vjqwDl`. Its
verified sibling `.inventory.json` has SHA-256
`19f38ee43db5356645b93d2746fc8d593543da5a527daaa48b8f6f198b332cee`.

### Offline proposal comparison verification

Revision `8a0ae66c5` compared the before and retry receipts from both packaged
OpenSSH rollout captures with SSH absent from the executable path. Each replay
reported that the first host's two locked packages changed from install to keep.
It preserved both recorded generations and the second host's empty changes.
Comparison with the same retry receipt returned 0 on each architecture.

The native fixture covered action, installed version and permission changes,
added and omitted rows, stable ordering, and refusal of a stale receipt pin,
different host pins, different lock bytes, or incomplete locked package coverage.
Both AArch64 and x86-64 Linux executables linked statically.

The source patch, binaries, input receipts and output are retained in
`~/.local/state/vinix/section18-fleet-review-diff.UdMIQo`. Its verified sibling
`.inventory.json` has SHA-256
`3abfdf8a2ea58ba23eec78e9bd75097d25dc58221eead18ae8f54be27df9a9e6`.

### Full reviewed coverage qualification

Revision `132195067` passed the local fixture and two-target packaged OpenSSH
suites on AArch64 HVF and x86-64 TCG. Reversed receipt and inventory rows still
produced coverage in alias order. Both guest runs saved both hosts and both
locked packages before the rollout, after the first apply, and after the final
apply, with exit statuses 3, 3, and 0. A changed lock on the second guest
returned 1 before publication. The local fixture also refused missing and
changed reviewed inventory rows before opening SSH and ignored an unreviewed
alias. The fleet CLI linked statically for both Linux architectures.

The x86-64 fixture directed Limine's archive extraction to private RAM after
the host temporary filesystem ran out of space. The proof includes the
one-line scratch path change, commands, source patch, guest and host logs,
review and coverage records, and the matching original and restored typed
inventories. It is retained at `~/.local/state/vinix/section18-fleet-full-audit.pvMBIX`.
The verified sibling `.inventory.json` has SHA-256
`052179ee8908239f356892ffe7e359eaeabc1bf7b3ce3128466205945d3bfb1c`.
The complete guest archives are retained in
`~/.local/state/vinix/section18-fleet-archive-retention.99L1Wf`. Their SHA-256
values match the original RAM copies. Restoring each retained archive matched
all 274 typed entries, including permissions and symbolic-link targets.
The verified sibling `.inventory.json` has SHA-256
`9bd36efd049fe4bfcb3a032e0eaed876f6d0efe84a8ea244ffecebde527b1e2e`.

### Full fleet JSON audit qualification

Revision `6051e92ef` passed the native fleet and deployment-audit protocol
fixtures. The fleet fixture checked the exact JSON, alias order, refusal of
changed local inputs before SSH, and exclusion of an unreviewed alias. It
also checked that invalid dependency coverage and failed requests yield
`unavailable` while the command continues checking the other hosts.

The packaged OpenSSH guest pairs passed on AArch64 HVF and x86-64 TCG. Each
run observed drift on both hosts, kept one host's drift when the other host's
lock changed, and verified a mixed result and a complete match after the
reviewed rollout. Both Linux workstation binaries linked statically.

The source patch, pinned inputs, guest workspaces, binaries and logs are in
`~/.local/state/vinix/section18-fleet-audit-all.mVRd6w`. The verified sibling
`.inventory.json` has SHA-256
`510f0008af361d3a7cb7cd0488c5121752514c6acecb6c13b98e36f228a363ed`.
