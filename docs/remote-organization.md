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

## Rotate or revoke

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

## Qualification

The account-store tests check fingerprint pinning, malformed input, protected
paths, rotation and revocation.
[Account-store tests](../tools/accounts/accountcore/ssh_organization_test.v)

Run the standalone fixture as init on a disposable image with the network-tools
and account tools layers. It requires the production OpenSSH drop-in and
account-file modes. It checks
login and terminal access, forwarding refusal, invalid and expired
certificates, account locks, revocation and reuse of a removed uid. The
serial pass marker is `VINIX ORGANIZATION SSH: PASS`.
[Guest fixture](../tests/network/sshd-organization-smoke.v)

```sh
v -path '@vlib|@vmodules|.|tests/hardware-platform' run tests/network/run-organization-ssh.v \
    aarch64 KERNEL ALPINE_MINIROOTFS NETWORK_STAGE NEW_STATE_DIR
```

Use `x86_64` with the matching kernel and package inputs for amd64.

The host assertions and both QEMU runs passed on December 1, 2026. The
guest account tools and fixture were built from this change. The kernels
came from the prepared November 28 release at `4c53fc9c3839`. The serial logs,
QEMU arguments, tested binaries and `SHA256SUMS` are retained in
`~/.local/state/vinix/s18-ssh.DkIBHK`.

Use reviewed local hostname mappings for managed static name resolution.
[Managed host mappings](managed-hosts.md)

The directory principal is provisioned explicitly on each host. Live
directory lookup, automatic enrollment and revocation, managed network
profiles, and fleet orchestration of packages and system updates remain open.
