# Review a signed system image candidate

`vinix-system-update` reviews a local release directory on a workstation.
Record the target architecture and installed release from the target machine.
`vinix-admin updates status` displays its installed release tag. Obtain the
expected release tag, full source commit ID, and trusted OpenSSH allowed
signers through the release workflow. [Signed release verification](release-management.md#verify-a-signed-release)

Build the tool from a trusted checkout with V. The verifier invokes the
workstation's `ssh-keygen`.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts' \
    -o /tmp/vinix-system-update tools/system-update
```

Keep `SHA256SUMS`, `SHA256SUMS.sig`, and the ISO and image inventory for the
target architecture in one directory. Include the package receipt when the
image inventory references one. Pass `x86_64` or `aarch64` as the target
architecture even when the review workstation has a different architecture.

```sh
/tmp/vinix-system-update review "$release_directory" "$allowed_signers" \
    x86_64 "$installed_tag" "$expected_tag" "$expected_commit"
```

The command authenticates the release checksum list as `vlang/vinix`, compares
the declared installation marker, architecture, and commit with the selected
release, and hashes all bytes of the selected ISO. A referenced package
receipt must match its authenticated digest and identify the same ISO and
architecture. Dated stable and preview releases must advance within the
target's existing channel. For releases on the same day, `-2`, `-3`, and
later suffixes are compared numerically.

The JSON review includes both tags, the release commit, the chosen asset
lengths and hashes, and a fingerprint that binds the review to the trust
file and release checksums. To confirm the review again with current target
information, pass the approved fingerprint followed by the same arguments.

```sh
/tmp/vinix-system-update check "$approved_fingerprint" \
    "$release_directory" "$allowed_signers" \
    x86_64 "$installed_tag" "$expected_tag" "$expected_commit"
```

This is a read-only review of the candidate and caller-supplied target
identity. The installed system still needs a live test boot and a verified
backup before maintenance. [Installed system maintenance](release-management.md#maintain-an-installed-system)

## Qualification

The focused test requires `ssh-keygen` and `xorriso`. It signs disposable ISO
bundles and checks both architectures, same-day ordering, stale fingerprints,
changed assets, omitted receipts, and identity mismatches. The original release
signature suite exercises the shared verifier with the existing CLI.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts' test \
    tools/system-update build-support/isoboot/releasesignature
```

The integration fixture captures and verifies both image inventories with the
release's image manifest tool, signs their common checksum list, and runs the
review and check commands. Build the [image manifest and signature tools](release-management.md)
and pass their executable paths to the fixture.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts|build-support' run \
    tests/system-update-review "$image_manifest" "$release_signature" \
    /tmp/vinix-system-update "$new_fixture_directory"
```

Revision `98dd8f17a` passed the two review cases and the existing release
signature test. The integration fixture verified signed x86-64 and AArch64
ISO bundles and produced byte-identical reviews before and after fingerprint
approval. The bundles used minimal ISO files and a disposable workstation key.

The complete fixture workspace, binaries and test logs are retained in
`~/.local/state/vinix/section18-system-update.LFrUST`. Its verified adjacent
`.inventory.json` has SHA-256
`c19b84e1071e6e57be49fb57891d705af97af5250520c93a5088395a1ef7ea83`.
