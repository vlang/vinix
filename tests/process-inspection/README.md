# Process inspection regression

This static guest init validates Linux `PR_GET_DUMPABLE` / `PR_SET_DUMPABLE`
and `process_vm_readv` / `process_vm_writev` on both syscall tables. It checks
fork/exec and effective-credential transitions, scatter/gather copies,
self demand pages, COW restrictions, page protections, partial transfers, malformed
vectors, same-user authorization, `/proc` maps and executable-link access,
and concurrent inspection versus exec/exit and munmap/remap.

Remote inspection retains the selected address space until the copy finishes;
exec/exit may detach it but cannot destroy it while it is in use. Authorization
is checked once when acquiring that address space, using real credentials for
`process_vm_*` and effective credentials for `/proc`. Later operations observe
dumpability changes. Capabilities from a distinct noninitial user namespace do
not grant access to the initial namespace.

Cross-process copies currently require target pages to be resident. An absent
page returns `EFAULT`, or a byte count if an earlier part transferred. This
restriction avoids faulting through mapping ranges that another process can
unmap while the fault resolver is outside its page-map lock. Self inspection
uses ordinary demand faults and COW resolution.

All remote writes also require the page to be writable without COW. Rejecting
remote demand/COW allocation prevents an
inspection syscall from bypassing the target's `memory.max`. The regression
creates a limited target and checks resident access succeeds, missing-page and
fork-shared COW writes fail, and `memory.current` stays unchanged. Extending
these cases needs pinned mapping-range lifetimes and stable remote cgroup
charging during target exec/exit.

After building the kernel for the selected architecture, run:

```sh
tests/kernel-gaps/run-native \
  --source tests/process-inspection/test.c --kernel-dir kernel \
  --arch aarch64 --expect 'VINIX PROCESS INSPECTION: PASS'
```

Repeat with `--arch x86_64` after an x86-64 build. The runner compiles the test
against the appropriate static musl sysroot, boots an isolated QEMU guest, and
rejects missing verdicts, `FAIL:` output, and kernel failures. `ptrace`, register
control, single stepping, and ELF core generation are separate work; these
tests do not claim to provide them.

## Blocked syscall snapshots

Read `/proc/<pid>/syscall` for the process leader or
`/proc/<pid>/task/<tid>/syscall` for a particular thread. The line contains
the decimal syscall number, six hexadecimal arguments, and the user SP and
PC saved on syscall entry. When the target is runnable or there is no stable
in-flight syscall record, the file reports `running`. A thread sampling
itself sees the syscall making the read. Read the line in one operation if
the target can change state between reads.

Each read checks filesystem credentials, dumpability, user namespace and
mandatory access policy through the process inspection gate. A retained
descriptor is denied with `EPERM` after access is revoked and returns `ESRCH`
after the task exits or exec replaces it. Reopen the path to sample the new
task after exec.

```sh
tests/kernel-gaps/run-native \
  --source tests/process-inspection/syscallfixture/core.v \
  --kernel-dir /path/to/kernel --arch aarch64 \
  --expect 'VINIX SYSCALL SNAPSHOT: PASS' \
  --expect 'VINIX USER STACK SAMPLE: PASS'
```

Repeat with an x86-64 kernel and `--arch x86_64`. The V fixture reads its own
sample and samples a pipe-blocked child and worker as UID 1000. It checks all
six arguments, userspace SP and PC, and retained-descriptor errors across
dumpability revocation, exec, process exit and thread exit. An invalid syscall
before the first self sample exercises the out-of-range return path.

On December 1, 2026, the snapshot fixture and the existing process inspection
regression passed under AArch64 HVF and x86-64 TCG with QEMU 11.1.3. The isolated
production builds used V `675daad`, Clang 23.1.5, and base `0ecab55c7` with the
snapshot patch applied. The extracted ISO kernels matched the built ELFs.
Source patch, tool wrapper, build logs, guest images, serial logs and hashes
are retained in `~/Library/Caches/vinix-codex/section17/proc-syscall-20261201`.

## Blocked user-stack samples

Vinix exposes `/proc/<pid>/user_stack` for the leader and
`/proc/<pid>/task/<tid>/user_stack` for a specific thread. Read the whole sample
in one operation with a buffer of at least 304 bytes. Each line is a hexadecimal
user instruction address, starting with the syscall entry PC and followed by up
to 15 saved return addresses.
`running` indicates that the sample raced or the thread lacks a stable syscall
record. `unavailable` indicates that the saved PC or SP lies outside userspace or
the saved PC lacks an executable mapping.

The sampler follows the native ARM64 or x86-64 frame pointer through resident
records within 1 MiB of the saved SP and within that SP's mapping. It stops at
the first unreadable or malformed record and verifies that each reported PC
belongs to executable user code. The walk is best effort for binaries built
with frame pointers. It leaves the target running under its normal scheduler
and emits addresses for symbolization against the matching binaries.

Stack reads require the process inspection checks for both filesystem and real
credentials and require the `proc` promise from pledged callers. The kernel
retains the address space only for the read and rechecks the permissions and
task incarnation before publishing addresses.
Reads fail with `EPERM` after access is revoked or `ESRCH` once the recorded
task is gone, including after exec replaces it.

The V fixture above also checks return addresses from a pipe-blocked child
and worker, truncation at a malformed return record, real-credential and
pledge denial, and reuse of open files across permission changes, exec and
exit.

On 1 December 2026, the stack and syscall fixture and the existing process
inspection regression passed under AArch64 HVF and x86-64 TCG with QEMU
11.1.3. The isolated production builds applied the sample patch to
`e39e4d92febefbfc0af5e4d59461f47757ef4fe6` using V `675daad` and Clang
23.1.5. The booted ISO kernels matched both built ELFs byte for byte.
The allocation scanner reported the same site counts and 161 allowlist
mismatches on the baseline and patched kernels.

The source patch, guest images, build and serial logs, and 145 verified
checksums are in `user-stack-proof.tar.zst` under
`~/Library/Caches/vinix-codex/section17/proc-user-stack-20261201`.
The archive SHA-256 is
`026b32c649442c2fa530e7484aeff6be1aa7b1c424457c904f259ffb8cdbdb65`.
Use `zstd --long=29 -dc` to unpack the tar stream.
