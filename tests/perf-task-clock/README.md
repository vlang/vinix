# Per-thread software perf event qualification

An ordinary process can open a Linux `PERF_TYPE_SOFTWARE` event on the calling
thread. `PERF_COUNT_SW_TASK_CLOCK` counts user and system CPU time in
nanoseconds. `PERF_COUNT_SW_CONTEXT_SWITCHES` counts the task's voluntary and
involuntary switches away from a CPU. Use `pid=0` or the caller's TID, `cpu=-1`,
`group_fd=-1`, and optional `PERF_FLAG_FD_CLOEXEC`.
`attr.disabled` controls the initial state. The default read format returns a
single native `u64` count. Enable, disable and reset operate on the shared event
across `dup` and `fork`. Each event follows the calling task through exec and
retains its final value after exit.

Select `PERF_FORMAT_TOTAL_TIME_ENABLED`, `PERF_FORMAT_TOTAL_TIME_RUNNING`,
`PERF_FORMAT_ID` and `PERF_FORMAT_LOST` in `attr.read_format` to append the
corresponding `u64` fields in that order. Both times measure CPU time while
the event was enabled. The event runs without multiplexing, so the two times
are equal. Resetting the count preserves that timing history. Read the same
event ID with `PERF_EVENT_IOC_ID`, even when `PERF_FORMAT_ID` is absent from
the read format. Counting mode reports zero lost samples. See the
[Linux perf UAPI](https://github.com/torvalds/linux/blob/v6.8/include/uapi/linux/perf_event.h).

Sleeping leaves the task clock unchanged while switching out to sleep adds to
the context-switch count. The switch counter uses the same task accounting as
`getrusage(RUSAGE_THREAD)`. CPU-wide or foreign-task monitoring, filters,
event groups, exit notifications, sampling, and hardware counters remain open.

## Run

Build matching kernels in separate worktrees. Run the fixture with the
repository's native guest runner and retain the outputs in fresh directories.
Set `VINIX_AARCH64_SYSROOT` if the ARM64 musl SDK is outside the repository's
default build directory. To share the exact ARM64 ELF with Linux for the
control below, follow the archive's fixture build commands and pass that ELF
with `--prebuilt-init` in place of `--source`.

```sh
tests/kernel-gaps/run-native --arch aarch64 --no-network \
  --kernel-dir /path/to/arm64/kernel --state-dir /path/to/arm64-results \
  --source tests/perf-task-clock/fixture/core.v \
  --expect 'PERF SOFTWARE EVENTS: PASS CONTEXT SWITCHES' \
  --expect 'PERF TASK CLOCK: PASS UID/GID 1000' --fail 'FAIL: perf task clock'
tests/kernel-gaps/run-native --arch x86_64 --no-network \
  --kernel-dir /path/to/x86/kernel --state-dir /path/to/x86-results \
  --source tests/perf-task-clock/fixture/core.v \
  --expect 'PERF SOFTWARE EVENTS: PASS CONTEXT SWITCHES' \
  --expect 'PERF TASK CLOCK: PASS UID/GID 1000' --fail 'FAIL: perf task clock'
```

For a Linux control, install the ARM64 fixture from the Vinix run as
`/sbin/init` on a disposable ext4 disk with `/dev`, `/proc`, `/run`, `/sys`
and `/tmp` directories. Boot the Linux guest with a matching initrd, the disk
as `/dev/vda`, and the kernel command line below. The fixture sets the guest's
`perf_event_paranoid` to 0 before dropping to UID/GID 1000. Use a guest with
no network and a snapshot of the disk.

```text
console=ttyAMA0 root=/dev/vda rootfstype=ext4 rw rootwait init=/sbin/init panic=1 -- --linux-control
```

## December 2, 2026 qualification

The isolated Vinix AArch64 and x86-64 QEMU guests passed at UID/GID 1000. The
byte-identical AArch64 fixture passed on Ubuntu Linux 6.8.0-147-generic.
Both systems exercised short reads, invalid pointers and attributes,
close-on-exec, CPU work versus sleeping, enable/disable/reset, shared
descriptors across fork, thread exit, and exec from both leaders and workers.

The Vinix runs also exercised 400 last-reference descriptor replacements
against 500 concurrent procfs opens. All 18 ARM64 slab classes and all 14
x86-64 classes showed zero growth over 512 additional open/dup/read/reset/close
cycles after warm-up. The procfs exercise checks progress during replacement.
The independent lifetime review covered the lock order, exec handoff,
descriptor adoption failures, and task exit.

The repository-wide allocation scanner reported 161 existing allowlist
violations. A clean baseline run reported the identical 161 violations and
the same allocation-site count on each architecture.

The base was `e5f86b795259df6cdc7e14b37f41637fd5369cbf` plus the archived scoped
source patch. The builds used V `edda834`, Clang/LLD 23.1.5, and
`KERNEL_LINK_RANDOMIZE=0`. The fixture used musl cross GCC 14.2.0 and the
runner's `--prebuilt-init` option to preserve the exact Linux control ELF.
The ARM64 Vinix guest ran on QEMU 11.1.3 HVF with four vCPUs. The x86-64
TCG guest and ARM64 Linux HVF guest each used two vCPUs. Extracting each ISO
confirmed the kernel and fixture identities. Extracting the Linux ext4 disk
confirmed the same ARM64 fixture identity.

The external audit archive contains the source patch, commands and input
versions, boot inputs, console and build logs, and a SHA-256 manifest.

- Archive `/Users/alex/.local/state/vinix/section17-task-clock-20261202/qualification.tar.gz`
- SHA-256 `f95b3af81bd8f47f1d47f67c764d1bafc536110536d31a3607e7544b77621cb6`

## Read format and event ID qualification

On 2 December 2026, AArch64 Vinix under QEMU HVF, x86-64 Vinix under QEMU
TCG, and Ubuntu Linux AArch64 6.8.0-147-generic under QEMU HVF passed as
UID/GID 1000. The Linux guest ran the byte-identical AArch64 fixture.
The fixture checked all sixteen combinations of the four record fields,
including zero-length and short reads, exact record length, invalid ID
pointers, and a stable ID shared by duplicated descriptors. It also checked
that a reset preserves accumulated timing while the event is enabled and
while it is disabled.

Both Vinix runs also passed the existing lifecycle, concurrent descriptor
replacement and churn checks with zero growth across all reported slab
classes. The repository allocation scanner reported the same 161 violations
and identical per-architecture allocation counts in the candidate and clean
baseline. The dispatch inventory check and eight host test files passed.

The build used source base `567e2e14d` and the archived patch. Independent
readback matched the kernel and fixture in both native ISOs and the fixture
on the Linux disk. The archive contains all three boot images and logs,
generated code, commands, and 39 verified SHA-256 entries.

- Archive `/Users/alex/.local/state/vinix/section17-perf-read-format-20261202/qualification.tar.zst`
- SHA-256 `e3cde647f0eb7d5d90ff1b4853d6b5e289cadec3b916ee0dc04d59e7bc7dd6fd`

## Context-switch qualification

On 2 December 2026, the context-switch event passed on AArch64 Vinix under
QEMU HVF, x86-64 Vinix under QEMU TCG, and Ubuntu Linux AArch64
6.8.0-147-generic under QEMU HVF. Each fixture ran as UID/GID 1000. The
AArch64 Vinix and Linux guests ran the same fixture ELF. Independent
readback matched the fixture and kernel in each Vinix ISO and the fixture
on the Linux ext4 disk.

The fixture compared the new counter with per-thread `getrusage` during
eight blocking sleeps. It checked disabled intervals, shared reset across
`dup` and `fork`, preservation of CPU time metadata, and a frozen count
after the opening thread exited. Leader and worker exec each retained
enabled task-clock and context-switch events across image replacement.

The prior task-clock checks also passed. Both Vinix guests showed zero live
slab growth across 512 mixed counter cycles after warm-up, including all 18
AArch64 and all 14 x86-64 classes. The allocation scanner reported the same
161 existing violations and the same per-architecture site counts in clean
and candidate builds. The generated dispatch inventory check and all eight
coverage test files passed.

The evidence uses source base `3d167c1a4` and the archived scoped patch.
The archive contains both Vinix ISOs, the Linux ext4 disk, generated code,
commands, logs, pinned references to the reused Linux boot inputs, and 33
verified SHA-256 entries. Use a sparse-capable volume for ISO staging.

- Archive `/Users/alex/.local/state/vinix/section17-perf-context-switches-20261202/qualification.tar.zst`
- SHA-256 `55e66e1a0ee7b73566a3543ac63d38342b6cee707671e8e1081e4c7c695bb35f`
