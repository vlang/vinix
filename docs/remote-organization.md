# Organization SSH identities

Vinix can bind an organization SSH certificate principal to an existing
ordinary account using a pinned Ed25519 certificate authority. The binding
identifies the local account by both username and UID. The organization
continues to issue and expire user certificates, while Vinix retains control
of account admission, group membership and administrative elevation.

## Enroll an account

On a Vinix installation with the network-tools layer, confirm the public
authority key's `SHA256:…` fingerprint over a trusted channel. On the Vinix
host, enroll the certificate principal using that independently verified
fingerprint:

```sh
sudo /usr/sbin/vinix-account ssh-enroll alice alice@example.org 'SHA256:VERIFIED_FINGERPRINT' < organization-ca.pub
sudo /usr/sbin/vinix-account ssh-status alice
```

The local account must exist before enrollment. Each account has one managed
principal and one authority key. The principal is matched literally and is
case-sensitive. The fingerprint pins the public key itself and ignores the
optional comment. Enrollment atomically publishes a root-controlled record
under `/etc/ssh/vinix-organization/`. OpenSSH reads it during authentication.

The organization issues a time-limited OpenSSH user certificate for the
enrolled principal. A user connects with the corresponding client key and
certificate, using the local account's name as the SSH username:

```sh
ssh -o IdentitiesOnly=yes -i ~/.ssh/work -o CertificateFile=~/.ssh/work-cert.pub alice@vinix.example.org
```

OpenSSH checks the signature, certificate validity and principal. The
managed entry permits a terminal and denies SSH agent, TCP and X11 forwarding
as well as execution of the user's SSH startup hooks. Vinix checks local
account locks and expiration through PAM. A locally configured user
`authorized_keys` entry remains an independent credential with its own rules.
[OpenSSH authorized key and certificate rules](https://man.openbsd.org/sshd#AUTHORIZED_KEYS_FILE_FORMAT)

### Review enrollment with LDAP

A workstation can look up a proposed enrollment in an organization's LDAP
directory. Select the LDAP server and base DN, and obtain its PEM trust bundle
from the directory administrator. The base must allow anonymous searches for
`uid` and `mail` on `inetOrgPerson` entries over TLS. Choose a base where
directory administrators maintain both attributes. Each eligible account has
one case-sensitive `uid` and one `mail` value suitable as its SSH principal.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts' \
    -o /tmp/vinix-ssh-directory tools/ssh-directory
/tmp/vinix-ssh-directory directory.example.org 636 ldap-ca.pem \
    'ou=people,dc=example,dc=org' alice
```

The tool uses LDAPS and checks the named server's certificate against the
supplied bundle. It reports the server, trust bundle digest, search base,
account and principal after the `uid` and `mail` searches each return the same
unique mapping. The result preserves the principal's case. OpenSSL development
headers and libraries are required to build the workstation command.

Review the returned account and principal together. Enroll that pair with
the account command on each selected Vinix host and provide the independently
verified Ed25519 SSH authority as above. The workstation result is a proposal.
Vinix authorizes enrollment locally and uses the local enrollment during login.
Review again before enrolling a changed directory mapping. Revoke the local
enrollment when the organization withdraws access.

### Reconcile an existing enrollment with LDAP

Export a snapshot for one enrolled account on the Vinix host. The snapshot
includes the account name and UID, case-sensitive principal, SSH authority
fingerprint, and a digest that identifies the local enrollment.

```sh
sudo /usr/sbin/vinix-account ssh-snapshot alice > alice.enrollment.tsv
```

Transfer the snapshot to the workstation and specify the same directory
server, trust bundle and search base used for enrollment. Use a base with
authoritative visibility for the account's `uid` and the enrolled `mail`
principal. The command accepts one snapshot with a mail-shaped principal.

```sh
/tmp/vinix-ssh-directory --reconcile directory.example.org 636 ldap-ca.pem \
    'ou=people,dc=example,dc=org' < alice.enrollment.tsv > alice.review.tsv
```

The report includes the endpoint, trust digest, search base, result and
original snapshot. `match` confirms the current principal. `drift` shows
the directory's new principal for review before a separate `ssh-enroll`.
`absent` requires successful empty searches for the exact `uid` and enrolled
`mail`, followed by a second empty `uid` search over the same verified TLS
connection. Connection, TLS and search failures, ambiguous results and a
principal reassigned to another account produce an error with empty output.

Read the report, check the directory provenance and confirm the withdrawal
with the organization. Keep the reviewed file under administrator control.
When the result is `absent`, the administrator can apply it explicitly on
the original Vinix host.

```sh
sudo /usr/sbin/vinix-account ssh-revoke-reviewed alice < alice.review.tsv
```

The command verifies the report's account, UID and enrollment against the
current store under its exclusive lock. It removes only the matching
organization SSH enrollment. Local accounts, passwords, groups and home
directories remain available. Restaging an enrollment requires a fresh
review, even when the principal and authority stay the same.

### Review a batch of existing enrollments

On the Vinix host, nominate up to 16 distinct accounts in one capture. The
account tool reads their enrollments under the same shared account lock and
writes one snapshot line per account in the order supplied. An unknown or
unenrolled account, an invalid or repeated name, or an enrollment without
a valid directory mail principal aborts capture before any rows are written.

```sh
sudo /usr/sbin/vinix-account ssh-snapshot-batch alice bob > enrollments.tsv
```

Transfer the file to the workstation. It checks every snapshot with the
same directory server, trust bundle and search base, then emits one complete
review per account in input order. Any invalid snapshot, ambiguous match
or LDAP failure aborts the batch before it writes a report.

```sh
/tmp/vinix-ssh-directory --reconcile-batch directory.example.org 636 ldap-ca.pem \
    'ou=people,dc=example,dc=org' < enrollments.tsv > batch.review.tsv
/tmp/vinix-ssh-directory --select-review alice < batch.review.tsv > alice.review.tsv
```

The selector verifies the report count, each review and the shared directory
provenance before extracting one existing-format report. Review that report,
confirm any withdrawal with the organization, and explicitly apply a selected
`absent` result on the original Vinix host with `ssh-revoke-reviewed`. The
host rechecks the selected enrollment's UID and generation before removing it.

### Discover a host's enrollments for one authority

Use the independently verified OpenSSH authority fingerprint to discover
current enrollments without listing account names. The authenticated command
records the caller and outcome in the host's private authentication audit.

```sh
umask 077
vinix-admin users ssh-inventory 'SHA256:VERIFIED_FINGERPRINT' > enrollments.tsv
```

The host captures the current ordinary accounts and their enrollments under
one shared account lock. It exports complete rows for the selected authority
in account name order. The resulting file feeds the same `--reconcile-batch`
and `--select-review` commands above. There are zero rows when the authority
has no current enrollments. If the selected authority has more than 16
enrollments or a principal that lacks a directory mail value, the command
fails before writing rows. Use explicit nominations for a smaller batch.

Keep the exported inventory under administrator control. Applying a
withdrawal still requires selecting one reviewed absence and asking the
original Vinix host to recheck that account's enrollment.

### Review SSH enrollment across pinned hosts

Use `vinix-ssh-directory` on a macOS or Linux workstation with the
[six-field fleet inventory](fleet-deployment.md#prepare-the-inventory-and-lock).
The directory review uses the named administrator, address, port and pinned
Ed25519 SSH server key from each selected row. The deployment lock path is
required by the shared inventory format. Use `/unused` for a host without
a package deployment lock.

Select up to eight distinct host aliases and one SSH user authority
fingerprint. Enter the Vinix administrator password separately for each
named host at a foreground terminal. The client passes each password to the
fixed `vinix-admin users ssh-inventory` command after OpenSSH authenticates
the pinned server and logs in with a public-key identity. Each host supplies
up to 16 snapshots from one account lock. The LDAP client verifies the
directory's TLS certificate and hostname and looks up each enrollment.

```sh
/tmp/vinix-ssh-directory --review-fleet inventory.tsv nightly-ssh-review \
    "$ssh_user_ca_fingerprint" directory.example.org 636 ldap-ca.pem \
    'dc=example,dc=org' lab-one lab-two
/tmp/vinix-ssh-directory --inspect-fleet nightly-ssh-review
```

The command creates the private receipt directory only after all the
selected hosts return valid inventories and all required LDAP searches
succeed. A host with no enrollments for the specified authority is listed
with an empty inventory and requires no LDAP query. Inspect the directory
source, authority, host identity and individual results before using a
receipt. Collection takes place independently on each host.

Record the approved digest at each review. Compare two approved receipts
offline to see enrollment and directory changes across the same pinned hosts.
[Compare fleet directory receipts](fleet-directory-comparison.md)

Select an `absent` result for exactly one host and account using the
approved SHA-256 printed by `--inspect-fleet`. The current inventory must
match the reviewed row. The selector prints the destination and its pin
on standard error and writes the single report to standard output.

```sh
/tmp/vinix-ssh-directory --select-fleet-review inventory.tsv nightly-ssh-review \
    "$approved_receipt_sha256" lab-two alice > alice.lab-two.review.tsv
```

Transfer the selected report to that verified host through the existing
administrative channel. Run `sudo /usr/sbin/vinix-account ssh-revoke-reviewed
alice < alice.lab-two.review.tsv` there only after approving the absence
finding. The host checks that the enrolled account and its revision still
match. Fleet collection and selection leave each host's enrollment intact.

## Check and renew a user certificate

To check a candidate Ed25519 user certificate against the current enrollment,
run this read-only command on the Vinix host.

```sh
sudo /usr/sbin/vinix-account ssh-check-certificate alice < work-cert.pub
```

The check authenticates the OpenSSH certificate with the enrolled CA, requires
the exact enrolled principal, and checks the finite validity window against
the host clock. Its tab-separated output gives the account name, UID,
principal, authority fingerprint, `serial`, `valid-after`, `valid-before`,
and `critical-options`. Times are seconds since the Unix epoch. A result of
`critical-options=true` means the certificate carries additional restrictions.
The live SSH handshake still checks private-key possession, server policy,
certificate options such as source address, and local account admission.
[OpenSSH certificate format](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/PROTOCOL.certkeys)

### Issue and renew on a workstation

Build the workstation command from this checkout. It uses the local
OpenSSH `ssh-keygen` and the agent selected by `SSH_AUTH_SOCK`.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts' -o /tmp/vinix-ssh-issue tools/ssh-issue
```

On the organization signing workstation, start a shell with a dedicated
local agent.

```sh
ssh-agent /bin/sh
```

In that shell, load the signing key. Supply the authority's public key and
independently verified pin, the enrolled principal, a new positive serial,
the lifetime in minutes, the user's public key, and a new destination path.

```sh
ssh-add -t 600 /secure/organization-ca
/tmp/vinix-ssh-issue /secure/organization-ca.pub 'SHA256:VERIFIED_FINGERPRINT' \
    alice@example.org 42 480 work.pub work-42-cert.pub
exit
```

The issuer signs one exact principal with a lifetime of 1 to 480 minutes and
allows five minutes of clock skew at the start. The only extension permits a
terminal. It verifies the signed certificate before atomically publishing a
new file and prints the serial and validity bounds. The issuer reads public
key files and the agent performs the signing. Choose serials through the
organization's issuance records.

Renew before `valid-before` by issuing with the same authority and principal
and a new serial and destination. Preflight the new public certificate against
the existing enrollment, then give it to the user to select through
`CertificateFile`. The previous certificate retains its original validity
window. [OpenSSH signing and validity options](https://man.openbsd.org/ssh-keygen)

## Rotate or revoke an enrollment

Run `ssh-enroll` again with the verified fingerprint and replacement
authority file to replace the current enrollment. Run
`sudo /usr/sbin/vinix-account ssh-revoke alice` to revoke it. Removing an
account removes its enrollment, and a replacement account starts without
one even when the UID and username are reused. Lock the local account to
refuse new logins with any credential. Active sessions continue until closed.

## Remotely administer packages

Connect as your named Vinix administrator account and use the normal
password-backed elevation for changes. Copy reviewed organization
documents to the host via SFTP, then use `vinix-package policy-review`
or `vinix-package deployment-review` to inspect the complete proposal.
Pass its review fingerprint and file to the corresponding privileged
`policy-apply` or `deployment-apply` command. The package service
rechecks publisher trust, policy, proposal and installed state at
apply time. A deployment lock pins the complete application and runtime
set, including updates, and exposes removals during review.
[Package policy and deployment](application-distribution.md#offline-and-organization-deployment)

For additions across several named hosts, collect their individual proposals
and apply each reviewed transaction through a pinned SSH connection.
[Fleet deployment](fleet-deployment.md)

## Qualification

The account-store tests check fingerprint pinning, malformed input, protected
paths, rotation and revocation. The certificate tests use ephemeral keys
issued with OpenSSH and check the validity boundaries, signer and principal
matching, signatures, and input framing. They also build and run the account
command against a disposable account store before enrollment, during its
validity, and after revocation. Run the host tests with OpenSSH's `ssh-keygen`
on `PATH`.
[Account-store tests](../tools/accounts/accountcore/ssh_organization_test.v) · [Certificate tests](../tools/accounts/accountcore/ssh_certificate_test.v)

Run the standalone fixture as init on a disposable image with the network-tools
and account tools layers. It requires the production OpenSSH drop-in and
account-file modes. It checks
login and terminal access, forwarding refusal, invalid and expired
certificates, account locks, revocation and reuse of a removed UID. It checks
the certificate preflight against the same enrollment and several refused
certificates. It also applies a fixture directory absence report using the
installed account command. An identical restage invalidates the older report.
A current report removes the organization certificate grant while leaving
the account files, home data and independent SSH key usable. The serial pass
markers are `VINIX REVIEWED SSH RECONCILIATION: PASS` and
`VINIX ORGANIZATION SSH: PASS`.
[Guest fixture](../tests/network/sshd-organization-smoke.v)

```sh
v -path '@vlib|@vmodules|.|tests/hardware-platform' run tests/network/run-organization-ssh.v \
    aarch64 KERNEL ALPINE_MINIROOTFS NETWORK_STAGE NEW_STATE_DIR
```

Use `x86_64` with the matching kernel and package inputs for amd64.

Append the path to the compiled `vinix-ssh-issue` as the final argument to
exercise workstation issuance too. The host uses a disposable SSH agent and
signing key. The guest receives the public authority key, two public
certificates and a disposable client key. The guest checks that the initial and
renewed certificates pass preflight, reach the enrolled account, allow a
terminal and deny forwarding. The additional pass marker is
`VINIX WORKSTATION SSH ISSUER: PASS`.

Run the issuer's host test with OpenSSH tools on `PATH`.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts' test tools/ssh-issue
```

The enrollment and login checks passed on both QEMU architectures with the
account tools from `cc05c6e974`. The kernels came from the prepared November
28 release at `4c53fc9c3839`. The serial logs, QEMU arguments, tested binaries
and `SHA256SUMS` are retained in `~/.local/state/vinix/s18-ssh.DkIBHK`.

The certificate preflight passed the OpenSSH-backed host test, including
the `vinix-account` command, and built as a static program for AArch64 and
x86-64. The updated packaged OpenSSH guest passed on both architectures.
The guest used revision `2e558c5ed` with the fixture reporting its pass marker
after the listener stopped. The guest workspaces retain the fixture patch,
kernel digests, compiled tools, and serial logs. The retained workspaces
and verified adjacent inventory receipts are under `~/.local/state/vinix`.

| Evidence | Workspace | Inventory SHA-256 |
| --- | --- | --- |
| AArch64 QEMU | `section18-organization-cert-aarch64-qemu` | `9b4ff28c9afdf93b10691f99c73ecc58146367bcee114882cc480124ba5e1dbb` |
| x86-64 QEMU | `section18-organization-cert-amd64-qemu` | `b968e574b5b1ff3adc143581e11960fbf00bffc39e57bf59d5dc481d5a8b0e16` |
| Signature, policy and command tests | `section18-organization-cert-cli` | `82bdbcd971782d6316a229abe38cad8c9213d28a1d3842a6708f8c39eb31e8d1` |
| Static account builds | `section18-organization-cert-host` | `9bf9363410eacce9b5ea860f696dc4f95a9ec7dc8dff22067926f31704d4f535` |

The workstation issuer in `041064f1e` passed the native OpenSSH integration
and the two existing account test files on macOS. The fixtures checked invalid
pins and requests, no-overwrite publication, renewal and authority rotation,
and rejection of a signed certificate with an extra extension. Both AArch64
HVF and x86-64 TCG passed the initial and renewed certificates through the
packaged OpenSSH listener. They used a host-side signing agent and guest
loopback SSH with disposable credentials.

The source patch, tested programs, complete guest workspaces and native logs
are in `~/.local/state/vinix/section18-organization-issuer/workstation-issuer-workspace.tar.gz`.
The archive matched the original workspace's bytes, paths, types, modes and
link targets. Its SHA-256 is
`5b86a9d912a55df447d09534ead514c2d08cd0da34c74593414c494e1510fffb`.

### Live LDAP fixture

Use a local OpenLDAP installation with the LDIF backend, its schema directory
and OpenSSL on `PATH`. The fixture starts a disposable LDAP server and a TLS
relay over loopback so the test uses explicit PEM trust on different slapd
builds. Workstation deployments point the command at the directory's LDAPS
listener.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts' \
    -o /tmp/vinix-account tools/accounts/account.v
v -cc cc -path '@vlib|@vmodules|.' -o /tmp/vinix-directory-fixture \
    tests/network/ssh-directory
/tmp/vinix-directory-fixture /tmp/vinix-ssh-directory \
    /path/to/slapd /path/to/slapadd /path/to/schema /path/to/new-state-dir \
    /tmp/vinix-account
```

The same fixture can pass its live LDAP listener to two disposable Vinix
guests. Build the [fleet workstation tool and QEMU launcher](fleet-deployment.md#packaged-openssh-in-qemu)
and append `--fleet` followed by the same launcher command and seven
arguments shown there. The LDAP fixture supplies the listener port and
certificate path. Run once per architecture with its packaged SSH root.

The fixture checks an exact lookup and refusal for an untrusted CA, a
certificate name mismatch, an absent search base, a case-folded account
match, duplicate accounts, a shared principal, multiple or missing mail
values, and a missing account. The parser tests also cover malformed framing
and unsolicited referrals.

The reconciliation cases use an isolated account store and verify match,
principal drift, absence, and refusal for LDAP ambiguity and failures.
They check that stale or misaddressed reports leave enrollments intact and
that a reviewed revocation preserves local account data and neighboring
enrollments.

The batch cases compare host capture with individual snapshots in nomination
order and check the 16-account limit and empty output on validation errors.
The captured rows feed a live lookup with match, drift and absence together.
The fixture also checks an ambiguous lookup after an earlier absence,
inconsistent or truncated reports, and application of a selected review
through the same local UID and generation check.

The ten live cases passed on macOS with the packaged OpenLDAP server using
revision `65103efd1`. Four parser checks passed with AddressSanitizer and
UndefinedBehaviorSanitizer, and the existing organization enrollment and
certificate test files passed.

The checked archive at `~/.local/state/vinix/section18-live-ldap/ldap-workspace.tar.gz`
contains the tested binaries, source patch, public test certificates and
logs. Its SHA-256 is
`4b98e624c276d79b088438c901b90a71884f9b5f34fce8bdb22d97889100d00e`.

Revision `9d6692690` passed all 26 live checks on macOS ARM64 with the
packaged OpenLDAP server and an isolated native account store. Four parser
checks passed with AddressSanitizer and UndefinedBehaviorSanitizer. The
organization enrollment, certificate and OpenSSH issuer interoperability
tests passed.

The checked archive at
`~/.local/state/vinix/section18-ldap-reconciliation/ldap-reconciliation.tar.gz`
contains the tested commands, source patch, public test certificates and
logs. Its SHA-256 is
`4a8fa690158d1f3fd776c429743c134862193e9b36745bf35dd1d0f965a10fd1`.

The installed-account reconciliation fixture at `76f6e6c38` passed on
AArch64 and x86-64 Vinix QEMU guests with the retained November 28 release
kernels and packaged OpenSSH. Both guests refused an absence report for an
identically restaged enrollment and refused replay after applying a current
report. The organization certificate lost access. A fresh SSH connection
using the independent authorized key still reached the local account's home,
and the account database files retained their original bytes.

The checked archive at
`~/.local/state/vinix/section18-ldap-vinix-guests/ldap-guest.tar.gz`
contains the tested account binaries, fixture and runner, QEMU arguments,
serial logs and input digests. Its SHA-256 is
`71ebf64578d4e02e7d109959ef92ca26d1653e68c8dc691b8606afdbcc9daac0`.

Batch revision `6e465fcda` passed all 30 live OpenLDAP fixture cases on macOS
ARM64. The account core suite and LDAP parser sanitizer tests also passed.
Both Vinix QEMU architectures passed the packaged OpenSSH reconciliation
fixture with the rebuilt account command. The verified archive at
`~/.local/state/vinix/section18-ldap-batch/ldap-batch.tar.gz` contains the
tested binaries, source patch, live LDAP results, and QEMU logs and input
digests. Its SHA-256 is
`298a260b9b78afdc6acbae1b70e13fe066e1b5fac5066d1d51a2bd162c1be7a6`.

Host batch capture at `95bcc1449` passed all 33 live OpenLDAP fixture
checks and all four account core test files. The fixture compared the
captured lines with individual snapshots, covered the 16-account boundary,
and verified that invalid nominations emit no rows. Both Vinix QEMU
architectures also passed the packaged OpenSSH fixture. The guests compared
the installed command's snapshots and refused an export requested by an
ordinary SSH login.

The checked archive at
`~/.local/state/vinix/section18-host-ssh-snapshot-batch/host-snapshot-batch.tar.gz`
contains the tested binaries, source patch, live LDAP results, QEMU input
digests, and serial logs. Its SHA-256 is
`16e4b92360201568e07bce9b3a65858367fa3c010649377849eb29086d694578`.

### Authority inventory qualification

Revision `3e91d6397` passed 36 live OpenLDAP checks on macOS and nine native V
test files. Discovery produced matching, drifted and absent reviews over
TLS. An ambiguous directory mapping, untrusted TLS, a selected non-mail
principal and a seventeenth enrollment each produced no reviewable output.
The ordered capture matched individual snapshots and excluded a separate
authority's enrollment.

Both AArch64 and x86-64 QEMU passed the packaged OpenSSH and authenticated
admin fixtures. An ordinary SSH login received no inventory. The authorized
admin command returned the installed snapshot and recorded the actor and
outcome without recording the directory principal.

The complete live and guest workspaces, source patch, tested binaries, logs
and input digests are in
`~/.local/state/vinix/section18-authority-inventory/authority-inventory.tar.zst`.
The decoded archive matched the original paths, bytes, types, modes and link
targets. Its SHA-256 is
`d11fed7680574e30f377a157a9bc3c158cbf1c6219d4ea4ec1ab079c14af7e7d`.

### Fleet directory qualification

Revision `0638afc8d` passed against two independently pinned packaged
OpenSSH guests on each of AArch64 HVF and x86-64 TCG. The workstation used a
live OpenLDAP server through a loopback TLS relay. It collected two independent
inventories, distinguished a match from drift for the same login across hosts,
and extracted each host's distinct absence for another login. The substituted
second host key, rejected administrator password and untrusted LDAP
certificate left no receipt. Selection refused changed pins, receipt hashes,
and match and drift reports. A different user authority returned empty host
inventories. Native parser tests rejected foreign-authority rows and mixed
provenance in a receipt.

All four guests confirmed local enrollment was intact and the host audit
attributed the inventory action to the administrator. The native LDAP fixture
also passed its 36 existing checks, and the package fleet regression passed.
The shared checkout's staged admin binary included an independent diagnostics
help entry, recorded as `shared-admin-help.patch` with the tested sources.

The retained workspace is `~/.local/state/vinix/section18-fleet-directory.T4ITJt`.
Its adjacent `.inventory.json` was checked against complete file bytes, sizes,
modes, types and link targets. The receipt SHA-256 is
`4c0eb1029191ff181e5ca944cba237c35668697f0c74cd41ef38cd26a82c49a7`.

Use reviewed local hostname mappings for managed static name resolution.
[Managed host mappings](managed-hosts.md)

The directory principal is provisioned explicitly on each host. Automatic
issuance, enrollment and revocation, and fleet orchestration of system image
updates remain open.
