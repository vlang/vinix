# Compare fleet directory receipts

Use `vinix-ssh-directory` to compare two retained
[fleet directory reviews](remote-organization.md#review-ssh-enrollment-across-pinned-hosts).
When accepting each receipt, inspect its scope and retain the SHA-256 from
`--inspect-fleet` with your review records. Supply those recorded digests and
put the receipts in the order you want to review them.

```sh
vinix-ssh-directory --compare-fleet \
    previous-ssh-review "$previous_receipt_sha256" \
    current-ssh-review "$current_receipt_sha256"
```

The command validates both private receipt directories and accepts the
comparison only if it can match the recorded digests. Both receipts must
have the same LDAP server and port, PEM trust bundle digest, search base and
SSH user authority fingerprint. They must list the same host aliases with
identical inventory rows, including the administrator, endpoint, pinned
Ed25519 host key and lock path. The order of hosts and accounts can vary.

The TSV starts with a version line, followed by both receipt digests and
the column names. The remaining rows list changes sorted by host alias and
account name. A mismatch or invalid receipt exits with an error before
writing the report.

- `added` and `removed` describe a host's local enrollment inventory for
  the selected SSH user authority. The previous or current columns are
  empty where the enrollment is missing.
- `changed` indicates a change to the directory result (`match`, `drift` or
  `absent`), the directory principal or the local enrollment. An absent
  result shows `-` for the directory principal.
- `enrollment-changed` is `true` when the account is present in both receipts
  and its enrollment snapshots differ, including a change in revision with
  the same principal. Account names are compared within each host alias.

Comparison reads the saved files offline and leaves the receipts and hosts
intact. To withdraw an enrollment, inspect the current receipt and use
`--select-fleet-review` with the current inventory and its approved receipt
digest to select a single `absent` result. Authorize the account withdrawal
on the pinned host using the existing reviewed withdrawal procedure.

## Verification

The native V suites exercised the change rows, reordered receipts and
scope checks. The built command compared a retained AArch64 fleet directory
receipt with itself, refused a wrong digest and another SSH user authority
with empty report output, and reproduced the single-account selector's
output from the prior build. The live LDAP fixture passed all 36 checks.

The tested sources are revision `745e38a7f248e643cdd53dce2d93b832411346bd`
with the retained `source.patch`. The build, test logs and command output
are in `~/.local/state/vinix/section18-fleet-compare.G8PyB8`. The SHA-256 of
the verified `checksums.sha256` is
`8e5c17821063c2e00de7962ac0a88e88175537e6a0603f45a39fc0637240e1f0`.
