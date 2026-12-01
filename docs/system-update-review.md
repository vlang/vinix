# Review and stage a signed system image candidate

`vinix-system-update` reviews a local release directory on a workstation and
can stage the approved assets for maintenance.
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

## Stage an approved candidate

Choose a new cache directory inside an existing directory owned by the
invoking user and protected from other writers. Use a local filesystem on a
macOS or Linux workstation that supports exclusive atomic directory rename
and directory flushes. Allow free space for the complete selected ISO and its
metadata.

```sh
/tmp/vinix-system-update stage "$approved_fingerprint" \
    "$release_directory" "$allowed_signers" \
    x86_64 "$installed_tag" "$expected_tag" "$expected_commit" "$new_cache_dir"
```

The command stages the selected ISO and image inventory, its package receipt
when present, and the original checksum list and signature. It verifies the
copied bytes with the supplied signer file, confirms the approved fingerprint,
and publishes the complete cache in one rename. The cache directory has mode
`0700`, and its files have mode `0600`. Keep the allowed-signers file in its
trusted location for later checks.

An existing destination is refused. If a copy or validation fails, or SIGINT
or SIGTERM interrupts preparation, the command removes the unpublished stage.
After an abrupt termination, a private `.vinix-update-*` sibling can be left
behind. Remove it once the associated staging process has exited. If a
post-publication flush fails, inspect and recheck the destination before
retrying.

Before using the cache, rerun `check` with the current installed release tag and
the trusted signers.

```sh
/tmp/vinix-system-update check "$approved_fingerprint" \
    "$new_cache_dir" "$allowed_signers" \
    x86_64 "$installed_tag" "$expected_tag" "$expected_commit"
```

Use the verified cache to prepare installation media. Follow the installed
system maintenance guidance for live testing, backups, and recovery.
[Installed system maintenance](release-management.md#maintain-an-installed-system)

## Qualification

The focused test requires `ssh-keygen` and `xorriso`. It signs disposable ISO
bundles and checks both architectures, same-day ordering, stale fingerprints,
changed assets, omitted receipts, and identity mismatches. It also checks cache
contents and permissions, insufficient disk space, cancellation after copying
starts, a concurrent destination claim, and corruption. The original release
signature suite exercises the shared verifier with the existing CLI.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools/accounts' test \
    tools/system-update build-support/isoboot/releasesignature
```

The integration fixture captures and verifies both image inventories with the
release's image manifest tool, signs their common checksum list, and runs
review, check, and stage. It moves the source bundle aside and verifies both
independent caches against their approved fingerprints. Build the image
manifest and signature tools and pass their executable paths to the fixture.
[Release management](release-management.md)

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

Revision `ae72903e6` passed the focused staging and shared signature suites
on macOS with APFS. Using the release tools, the fixture generated and signed
both x86-64 and AArch64 image inventories, staged only the selected assets,
and produced byte-identical checks from each cache after moving the source
bundle. V also generated C for the Linux target.

The fixture workspace, binaries, and logs are retained in
`~/.local/state/vinix/section18-update-stage.bb2tRm/evidence.tar.gz`. The
complete archive was checked against the original workspace. Its SHA-256 is
`643ff3ffd3bfbfd17cd931ed7e20ce9030637cfbffeee7efcdb7f4b0c935f695`.
