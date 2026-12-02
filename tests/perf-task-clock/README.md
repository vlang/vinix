# Per-thread software perf event qualification

An ordinary process can open a Linux `PERF_TYPE_SOFTWARE` event on the calling
thread. `PERF_COUNT_SW_TASK_CLOCK` counts user and system CPU time in
nanoseconds. `PERF_COUNT_SW_CONTEXT_SWITCHES` counts the task's voluntary and
involuntary switches away from a CPU. `PERF_COUNT_SW_PAGE_FAULTS_MIN` and
`PERF_COUNT_SW_PAGE_FAULTS_MAJ` count successfully resolved faults classified
as minor or major by the Vinix VM subsystem. Use `pid=0` or the caller's TID,
`cpu=-1`, `group_fd=-1`, and optional `PERF_FLAG_FD_CLOEXEC`.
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
`getrusage(RUSAGE_THREAD)`, along with the minor and major fault counters.
Vinix also counts faults resolved explicitly for kernel user-page access.
Linux separates perf delivery from resource accounting for kernel page
pinning and applies a separate major-fault rule after retries. See the
[Linux fault accounting code](https://github.com/torvalds/linux/blob/v6.8/mm/memory.c#L4994-L5055).
The aggregate `PERF_COUNT_SW_PAGE_FAULTS` event, CPU-wide or foreign-task
monitoring, filters, event groups, exit notifications, sampling, and hardware
counters remain open.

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
  --expect 'PERF SOFTWARE EVENTS: PASS MINOR FAULTS' \
  --expect 'PERF TASK CLOCK: PASS UID/GID 1000' --fail 'FAIL: perf task clock'
tests/kernel-gaps/run-native --arch x86_64 --no-network \
  --kernel-dir /path/to/x86/kernel --state-dir /path/to/x86-results \
  --source tests/perf-task-clock/fixture/core.v \
  --expect 'PERF SOFTWARE EVENTS: PASS CONTEXT SWITCHES' \
  --expect 'PERF SOFTWARE EVENTS: PASS MINOR FAULTS' \
  --expect 'PERF TASK CLOCK: PASS UID/GID 1000' --fail 'FAIL: perf task clock'
```

Use the matching prebuilt fixtures with the physical ext2 runner to
exercise major faults. Require the `PASS MAJOR FAULTS` and
`PASS MINOR FAULTS` markers in the serial log. The runner checks the stopped
disk with `e2fsck`. On x86-64 the kernel option selects the disposable
pre-seeded filesystem as its root.

```sh
tests/resource-accounting/run --arch aarch64 --kernel /path/to/arm64/kernel \
  --prebuilt-init /path/to/arm64-fixture --state-dir /path/to/ext2-results
VINIX_CMDLINE=vinix.disk=legacy tests/resource-accounting/run --arch amd64 \
  --kernel /path/to/x86/kernel --prebuilt-init /path/to/x86-fixture \
  --state-dir /path/to/x86-ext2-results
```

For a Linux control, install the ARM64 fixture from the Vinix run as
`/sbin/init` on a disposable ext4 disk with `/dev`, `/proc`, `/root`, `/run`,
`/sys` and `/tmp` directories. Boot the Linux guest with a matching initrd, the disk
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

## Page-fault qualification

On 2 December 2026 the two Vinix architectures passed as UID/GID 1000
using physically backed ext2 volumes. The byte-identical AArch64 fixture
passed on an Ubuntu Linux 6.8.0-147-generic ext4 guest. Every measured major
count matched per-thread `getrusage`. Minor counts matched or fell within the
four-event allowance for the counter control calls around the measurement.

| Workload | ARM64 Vinix minor / major | x86-64 Vinix minor / major | ARM64 Linux minor / major |
| --- | ---: | ---: | ---: |
| First touches in an anonymous reservation | 32 / 0 | 32 / 0 | 32 / 0 |
| Cold 128 KiB file mapping | 0 / 8 | 0 / 32 | 3 / 1 |
| Mapping after explicit cache priming | 8 / 0 | 32 / 0 | 3 / 0 |

The fixture checked initial zero counts and disabled intervals for the fault
events. The earlier shared-reset, task-clock and context-switch checks also
passed. The cache-primed
case used a file small enough to leave room for ext2 metadata in the device
cache. Exploratory large mappings could produce fresh block reads on remap.
Both stopped native disks passed `e2fsck`. Independent readback checked the
native ISOs and the installed x86-64 and Linux fixture binaries.

The existing resource-accounting fixture failed its 2 MiB ext2 warm-remap
assertion at `guest.c:195` on both the patched x86-64 kernel and the clean
`ba58bf261` baseline. Both runs used the same fixture ELF and legacy disk
selection. The failure is reproducible without the new perf events.

The 512-cycle churn check exercised all four event types. The event and
task-clock slab classes stayed flat on both architectures. All ARM64 classes
stayed flat, and the physical x86-64 run observed two additional 32-byte
objects. Independent review confirmed unchanged object ownership and slab
classes. A separate network-disabled x86-64 initramfs run showed all 14 slab
classes flat. The allocation scanner found the same 161 violations and identical
site counts in the baseline and candidate. All eight dispatch inventory test
files passed, and the fully regenerated inventory passed its check in the
isolated worktree.

The audit uses base `ba58bf261` plus the archived scoped source patch. Both
native ISOs and disks, the exact Linux control disk, and the logs are in a
49-file checksum-verified archive. The Linux boot inputs are pinned to the
earlier preserved qualification bundle.

- Archive `/Users/alex/.local/state/vinix/section17-perf-page-faults-20261202/qualification.tar.zst`
- SHA-256 `ca843192ab343b942ac55b8184105bf4c82bcbb8733bc15144ee910cf676e89a`
- x86-64 initramfs replay manifest `x86-isolated-SHA256SUMS` in the same directory
- Manifest SHA-256 `5342e5318a093d0463bd56a59ad5e9b5c29b1799fce0a4002294ae64b56b9b4a`
- x86-64 resource-accounting baseline `base-x-SHA256SUMS` in the same directory
- Manifest SHA-256 `d1845a500118ea0149a98b3a26134c54a550386056d29316247c367562e7bc98`
