# ANS and classic ext2 fixture controller

Run `tests/apple-ans/run.sh` for the native V command. `--state-dir FRESH-PATH`
retains artifacts; the default owner creates a private directory in `/tmp` and
retires it on success, failure or interruption. `--fixture ext2|ans` selects the
native model. `--arch aarch64|x86_64` requires `--kernel-dir` and
`--guest-state-dir`; `--build-only` stops after strict native objects and ELF.

`run.v` calls `applehost.copy_provider` and native module/serial producers.
Immutable C originals, compiler flags, allocator guards, exact output parity,
provider-call audits, guest markers and deadlines retain their existing policy.
The independent C/V fixture bodies and assertions have not changed.

The current isolated ANS provider copies only `core.v`, whose accounting calls
now depend on omitted `status.v`. ARM generation rejects `a_count_transfer` and
`a_count_flush`; the x86 backend also rejects the retained ARM assembly. The
original provider API uses the same native copy policy and has these same input
limitations. They remain errors, with no passing ANS fixture or guest claim.

`m5fixture` is a model of the SSD controller of an M5 Pro or Max, which the same
core drives in another way ([SSD](../../docs/apple-ans.md)). It has no C original;
the host run builds it under the same sanitizers and prints its groups last.

See [runner qualification](../apple-protocols/runners.md).

`git-mmap.v` checks a Gitly clone and a subsequent `.git/config`
rewrite on the writable ANS ext2 volume. Run the test from Vinix with an
empty directory on that mount.

```sh
v run tests/apple-ans/git-mmap.v /root/git-mmap-test https://github.com/vlang/gitly
```

The `ans_git_mmap_init` build define runs the same check as PID 1 with `/root`
as the destination parent and a bare mirror at `/gitly-source`.

On base `97e3305b2` with this fix, the production ARM64 kernel built and the
ANS/ext2 host fixtures passed. QEMU used the ANS filesystem with a VirtIO
disk in place of the SSD. The full clone and config rewrite passed with
private mappings enabled. Disabling them reproduced `ENODEV` on `.git/config`.
Both test volumes passed `e2fsck -fn`.

Evidence archive `~/code/vinix-artifacts/ans-git-mmap-20261201/evidence.tar.gz`
has SHA-256 `bcd9b56e8891b08231ed574a57a8ca93186faf0eef1e0ef3eb62f1f1cf8d9f5d`.
