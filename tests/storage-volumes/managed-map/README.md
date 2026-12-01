# Reviewed volume mapping

The guest builds the installed volume and account tools, boots a
disposable disk with a known MBR signature, and exercises the normal
`vinix-admin storage` commands. It creates read-only and writable mappings,
grows a mapping and removes a mapping. It checks occupied and reused slots,
stale geometry on a pinned descriptor, a changed boot identity, digest and
argument checks, the authentication audit, and denial for an ordinary account.
The host checks the backing disk's bytes.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' \
    run tests/storage-volumes/managed-map/run.v aarch64 KERNEL NEW_STATE_DIR
```

Use `x86_64` with an x86-64 kernel and the matching compiler. The kernel must
support the guarded volume ioctl introduced by revision `ac836fbe3`.
[Hardware-platform test setup](../../hardware-platform/README.md)

## Retained results

Revision `0870873cc` passed on AArch64 HVF and x86-64 TCG. The host
fingerprint and path tests passed with AddressSanitizer and
UndefinedBehaviorSanitizer. The freestanding C allocation audit passed on
both targets. The retained workspace contains the staged binaries, generated
C, source patch, kernel digests and serial logs.

The workspace is `~/.local/state/vinix/section18-reviewed-mapping`. The
verified adjacent `section18-reviewed-mapping.inventory.json` has SHA-256
`47e60297112207ad6de56eeb41e969613f53dfb465f307332c6b8ed835b3d35c`.

### Reviewed growth and removal

Revision `ac836fbe3` passed on AArch64 HVF and x86-64 TCG. The kernel builds
applied the storage change in isolated worktrees at `640d61ccd`. Both guests
preserved the backing disk byte for byte. The focused host suites passed
with AddressSanitizer and UndefinedBehaviorSanitizer. The volume lifetime
test ran 200 guarded growth and removal cycles with balanced references,
allocation counts and budget charges. The generated kernel checks confirmed
stack-only storage in the new ioctl functions. The kernel allocation scanner
reported identical results for the baseline and changed builds, including
161 existing allowlist mismatches. The unchanged AES-XTS oracle in the wider
host suite failed to compile with the installed V on both revisions.

The archive `volume-proof.tar.gz` is in
`~/.local/state/vinix/section18-reviewed-volume-lifecycle`. It contains the
source patch, both kernels and their generated C, guest workspaces, compiler
identities and test logs. The archive matched every retained source file,
path, type, mode and link target before the temporary worktrees were retired.
The archive SHA-256 is
`eb8f562c43d784d5d7cf891943f138da0dc10c7f33c6eeb8b2f4dd10ede592ae`.
The verified adjacent inventory receipt SHA-256 is
`33ee5f1039ba1915d26a75466f6b00dcd0d160afffa6ba499a7270c8dc500163`.

Revision `37426c596` updated the oracle for fallible AES cipher creation.
The full `tests/storage-volumes/host` runner then passed all three test
files with AddressSanitizer and UndefinedBehaviorSanitizer. The log and
staged sources are under `~/.local/state/vinix/section18-volume-host.pZvAdP`.
The `host.log` SHA-256 is
`41e583f436aacd8916f5530de8b3f60d3e466b15e26a26c3f6d0082cd4d10b00`.
