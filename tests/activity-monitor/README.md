# Activity Monitor process controls

The standalone guest checks process-wide suspend/resume with three busy threads
and one blocked sibling, blocked SIGCONT, repeated stop/continue notifications
from wait4 and waitid, killing a stopped process, nice, graceful SIGTERM cleanup,
and unprivileged signal/priority errors. Concurrent waiters verify that one reaps
and the other receives ECHILD; a 40-child test checks that every child can wake a
blocking wait. Every target is a child created by the test.

Build the desired kernel architecture first, then boot its regression:

```sh
tests/activity-monitor/run --repo /Users/alex/code/vinix --kernel /tmp/worktree/kernel --arch aarch64
tests/activity-monitor/run --repo /Users/alex/code/vinix --kernel /tmp/worktree/kernel --arch x86_64
```

`--repo` supplies the existing boot dependencies and userland sysroot; `--kernel`
supplies the already built isolated kernel. The desktop's owned-child action
tests are in `desktop/tools/tests/activity_controls_test.v`.

`process_tables.v` is a standalone QEMU guest init for the process snapshot
ABI. It checks both live device layouts and reads the extended snapshot 200 times
to verify the process identity, CPU time, thread count and unavailable GPU
marker. It also checks that both devices report the same resident set size as
`/proc/self/stat` when the same file pages are mapped twice. Use a QEMU guest
without native AGX accounting. It also reads final usage after reaping a child
that slept repeatedly, checks that an unprivileged reader cannot see another
account's record, and fills the fixed exit ring to verify eviction.

```sh
v -os linux -arch arm64 -cc aarch64-linux-musl-gcc -gc none -cflags -static \
    -o /tmp/check-process-tables tests/activity-monitor/process_tables.v
VINIX_KERNEL_DIR=/tmp/worktree/kernel scripts/run-aarch64.sh --no-build \
    --no-persist --serial --guest-init=/tmp/check-process-tables
```

For x86-64, compile with `-arch amd64 -cc x86_64-linux-musl-gcc` and use the
binary as `/sbin/init` in a test initramfs. The guest prints
`ACTIVITY-EXIT PASS` and `ACTIVITY-GPU-PROCDEV PASS` and remains available for inspection.

## Inspector history

Select a process and open its inspector's **History** tab. The tab shows
the unified cgroup path when present and the most recent 60 samples held by
the open inspector. CPU and GPU figures are cumulative time, memory is
resident bytes, and network figures are INET payload bytes. Event wakeups count
completed waits that entered the scheduler through the native event wait path,
including timer and signal returns. They exclude immediate reads, scheduler
preemption, and the number of physical CPU wakeups. The GPU counter is
available on backends that publish per-process engine time.

History also displays **Dispatches from idle** when the kernel publishes
`idle_dispatches` in the authorized process I/O snapshot. When a CPU's
scheduler finds no eligible thread, it marks that CPU and credits its next
dispatch to the selected process. A kernel task can consume the mark, and
an idle period can pass without an instruction that enters a hardware sleep
state. The statistic describes scheduling activity. Hardware wakeups and
energy need separate measurements. AArch64's idle-stack handoff to an
already runnable thread leaves the counter alone.

`/dev/process-exits` retains the most recent 256 exits for the current boot as
versioned records. Each record holds the wait status, accounting ID, monotonic
timestamp, CPU time, completed GPU time, peak resident bytes, network bytes and
event wakeups. The device filters each read by the caller's PID namespace, MAC
domain, credentials and tracing authority. The inspector joins a final record
using the accounting ID, so PID reuse cannot attach another process's usage.
An older kernel, a denied record or an evicted record leaves the inspector's
last samples visible. GPU work retired after the process exits falls outside
the final snapshot.

### Idle dispatch qualification

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/activity-monitor/idle-dispatches/run.v \
  --arch aarch64 --kernel /path/to/vinix --state-dir /path/to/state
```

Use `x86_64` with the matching kernel for the other target. The single-CPU
guest checks idle dispatches and event returns during sleeps, ordinary
handoffs while two processes stay runnable, fresh counters after fork, and
the ordinary account's process inspection boundary.

Revision `91b32b1fe` passed on AArch64 HVF and x86-64 TCG. Each guest
counted 16 idle dispatches and 16 event returns during 16 sleeps. The 128
runnable handoffs kept the idle dispatch count steady. The kernel builds
used `f5c229b13` with the scheduler and accounting changes from the
feature. The allocation scans agreed on all 385 normalized sites,
including the 161 existing allow-list differences. The emitted dispatch
branches only consume the CPU-local marker and update a counter. The
Activity runner passed all 77 integration and 15 lifetime checks.

The complete guest workspaces, kernel builds, generated C and host results
are in `~/.local/state/vinix/section18-idle-dispatches/idle-dispatches.tar.gz`.
The archive matched the retained workspace's bytes, types, modes and links.
Its SHA-256 is
`ff50a82ae5507276efe59b34bd1e1c3e1d6abfaac81fd08d83cc32ff5e652ca0`.
The post-commit hook built the AArch64 app. Live publication used that
linked ELF after retrying the staging copy. Its SHA-256 is
`64db0c54c0d2a968900fde345970c03bfa80dcaa1eada3a6bf99001ecb91f3ad`.

## Energy

Activity Monitor shows signed battery power, voltage, current and charge
history. **CPU package power (RAPL)** shows the boot CPU package's average
power in watts on supported x86-64 systems. The kernel publishes this
read-only value in
`/sys/class/powercap/intel-rapl:0/vinix_package_power_mw` from consecutive
thermal polling samples. Reads of this file use the cached samples.

The reading is unavailable until two valid polls have completed. Failed
reads, counter resets, samples more than five seconds apart, and a sample
more than five seconds old suppress the value. Older kernels and machines
without RAPL use the same unavailable state. The package reading is separate
from battery power and per-process energy instrumentation remains open.

### Package power qualification

Revision `2f5436f72` passed six thermal test files, 80 Activity integration
checks and 16 lifetime checks. Thermal tests cover rollover, reset and stale
sample handling. Activity tests cover the package value independently of
battery power, including a zero reading and missing or invalid data. The
repeated Energy view check retained zero bytes.

Isolated AArch64 and x86-64 kernels built from `d0e69f381` plus the feature
patch. Both thermal guests verified that the kernel leaves the package power
file absent when their virtual hardware exposes no RAPL registers. Physical
x86 hardware with RAPL remains unqualified. The post-commit hook built and
published the AArch64 Activity Monitor binary to the live app directory. Its
SHA-256 is
`cc102dfe0b90ca9e79770dbc3bce9eb5dbb2ec264b7349ddcc5e1fefa9f67689`.

The source patch, kernel builds, generated C, complete guest workspaces and
host results are in
`~/.local/state/vinix/section18-rapl-package-power/rapl-package-power.tar.zst`.
The archive matched the workspace's bytes, paths, types, modes and links.
Its SHA-256 is
`87448348174ae3934e7d7d1a4934c70216e66e74e095ff68e27021758602df37`.

## Groups

Open **Groups** in Activity Monitor to see the processes in the current
snapshot grouped by their full unified cgroup path as reported by procfs.
Each row shows the live process counts for the direct group and its subtree
when Activity Monitor can verify an accessible count file. A row labeled
**Sampled processes** counts the members in Activity Monitor's snapshot.
**Descendant limit** and **Depth limit** show the group's configured bounds
on the number of descendant groups and nesting levels below it. The view
shows `0` for a zero limit, **Unlimited** for `max`, and a dash when a limit
cannot be verified.
**Local freeze** reports the group's own `cgroup.freeze` value as **On** or
**Off**, with a dash when the control cannot be verified. An ancestor can
still freeze a group whose local setting is off.
**Group CPU time** reads the kernel's cumulative CPU time for the group and
its descendants, including work retained after members exit. **Sampled CPU
time** sums the cumulative time of currently sampled members when the kernel
group total is unavailable. **Charged memory** shows the group's hierarchical
anonymous commitment and kernel reservations from the controller's latest
snapshot. The kernel refreshes charges about once a second. **Sampled RSS**
adds the current sampled members' resident memory when a verified controller
snapshot is unavailable. Shared pages can contribute to multiple members'
resident sets. GPU time uses sampled members. Sampled CPU and GPU times
include work done before a member joined and can fall as members leave.

**Disk reads** and **Disk writes** show cumulative physical-device bytes
accounted to the group and its descendants. **Disk read operations** and
**Disk write operations** count completed device requests. All four totals
come from the same verified `io.stat` snapshot, include I/O retained after
a member exits and can include I/O from a group outside the process
snapshot. An unsupported or unverifiable group displays a dash. A verified
idle group reports zero.

**Devices with local I/O limits** counts the device IDs with any finite
byte or operation rate in the group's verified `io.max`. **Local I/O limit
types** uses the same snapshot to show the rates configured locally, in bytes
per second, operations per second, or both. A group with no configured
limits shows zero devices and **None**. An unavailable control shows a dash
for both fields. An ancestor can still impose its own disk limits. Disk usage
and local limits are sampled independently.

**Subtree tasks** counts threads in the group and its descendants. **Group
task limit** shows the configured limit, including zero or **Unlimited**.
Ancestors can impose their own limits. **Peak tasks** shows the largest
subtree task count over the group's lifetime. **Quota denials** counts
admission attempts rejected by this group's limit, including attempts from
descendants. A denial by an ancestor appears in that ancestor's counter.
Unavailable or invalid controls display a dash. These fields describe the
controller and can include tasks outside the current process snapshot.

**Memory pressure** shows the kernel's normal, high or critical state for
the group's memory controller. High corresponds to usage above `memory.high`.
Critical means usage reached the hard limit. **CPU throttle events** and
**Disk throttle events** count cumulative controller events. The three
values share the verified `resource.pressure` read with charged memory.
Without a complete pressure summary they show dashes. A measured zero
remains visible as zero.

**Scheduled CPU throttle time** uses `throttled_usec` from the same verified
`cpu.stat` snapshot as group CPU time. When quota throttling begins, the
controller adds the remaining duration of the exhausted period to the group
that ran out of CPU quota. The cumulative total survives member exit. The
global root and groups without a readable counter show a dash. Very short
intervals display in microseconds.
**CPU periods elapsed** shows the cumulative `nr_periods` count from the
same snapshot. The kernel advances the count when charging CPU work,
including for an unlimited local quota. Zero is a measured count. The
global root and groups without a verified field show a dash.

**Memory high threshold** and **Memory limit** show the selected group's
configured `memory.high` and `memory.max`. The controller's unlimited value
appears as **Unlimited**. Ancestors may impose tighter thresholds and limits.
**Memory high events** and **Memory limit events** show the cumulative
events charged to that group's controller. Each value comes from the same
verified pressure snapshot as charged memory. Missing or invalid fields show
their own dash.

**Peak charged memory** shows the highest charge recorded by the controller
for the group and its descendants, including work from processes that have
exited. It reads `memory_peak` from the verified `resource.pressure` snapshot
with current charged memory. A measured zero displays as a byte count. The
global root and older kernels without the field display a dash. The snapshot
avoids the process-table and page-map walk required by `memory.peak`.

**Out of memory events** counts OOM enforcement decisions charged to this
group's `memory.max`. **OOM kill targets** counts the processes selected for
`SIGKILL`. A group with `memory.oom.group=1` can select several processes
in one event. Both counters use a single verified `memory.events` read and
remain available after the targets exit while the view can identify the
group. A valid zero displays as zero. Each unavailable field displays a dash.

**OOM policy** shows the current setting from the group's verified
`memory.oom.group`. **Largest process** selects the process with the most
anonymous memory. **Whole group** selects all eligible processes in the
group and its descendants when that group's limit triggers enforcement.
An ancestor's limit uses the ancestor's policy. The global root and groups
without a verified setting show a dash. Policy changes preserve the
cumulative OOM counters.

**Swap usage** shows the logical nonresident anonymous bytes charged to the
group and its descendants. **Swap limit** displays the group's configured
maximum. A verified `max` displays as **Unlimited**, zero displays as a byte
count, and each missing or invalid value displays its own dash. Sampling
leaves the global root's swap fields unavailable to avoid a process-table
walk at every refresh. **Swap limit denials** displays the cumulative number
of swap reservations rejected by the group's own limit, including requests
from descendants. It reads `swap_max_events` from the verified
`resource.pressure` snapshot. The count survives member exit and limit
changes. A real group shown at a namespace root can report all three fields.

Group sampling runs while the view is active. It requires the process table
and the procfs status before and after a membership read to agree on a nonzero
accounting ID. The skipped count covers unavailable identities and records
beyond the snapshot limit. A member without a GPU counter makes its group's
GPU total unavailable. The view finds candidates in the caller's mount table
and checks the device and inode on the actual count descriptor against
`/proc/PID/cgroup_identity`. The identity includes the sampled process's
accounting ID and the group's path. Older kernels and inaccessible or
unverified cgroup mounts use sampled counts.

Activity Monitor opens `cpu.stat`, `cpu.max`, `resource.pressure`, `io.stat`,
`io.max`, `memory.events`, `memory.oom.group`, `memory.swap.current`,
`memory.swap.max`, `pids.current`, `pids.max`, `pids.peak`, `pids.events`,
`cgroup.stat`, `cgroup.max.descendants` and `cgroup.max.depth` relative to
the same pinned directory as the verified process-count file.
Live lookups refuse links and nested mounts.
Reading the pressure snapshot avoids a fresh walk of process page tables.
For the global cgroup root, Groups displays sampled CPU and resident memory
and dashes for disk, memory controls, pressure and tasks. Its task count
would require a process-table scan with the PID lock held. A cgroup namespace
rooted in a real group can display its verified counters. The view lists
groups represented in the process snapshot.

The Activity host test runner includes `tests/activity_groups_test.v` for
grouping, unavailable data, PID reuse, rendering and view navigation. The
allocation tracker also exercises repeated group sampling and scrolled frames.
With Groups source revision `8e7afefc8`, the host runner passed all 77
integration cases, including the six-language font check, and all four
Activity lifetime cases. The Groups test retained zero bytes after 24
sampling and drawing cycles. At that revision the stock runner stopped at
the Startup Apps allocation test, which retained 375,200 bytes. An independent
run also reproduced three preference fixture failures. The post-commit hook
built the AArch64 app and published it to the guest-sync store.

The evidence and executable are under
`~/.local/state/vinix/activity-resource-groups-20261201`. The checked inventory
receipt beside that directory has SHA-256
`edb9646a85b6e0c595492cb722fccae9762fbb8a78320fb5b74cfcd011af3a56`.

### Live group count qualification

Activity Monitor revision `ad2b8822b` passed 78 integration cases and all
15 heap cases. The Groups checks exercised a misleading mount, stale PID
identity, a changed membership path, malformed counts and a substituted
symlink. Twenty-four live count sampling and drawing cycles retained zero
bytes. The post-commit hook built and published the AArch64 app.

The AArch64 and x86-64 production kernels built from `fab0c9b73` with the
procfs and cgroup changes in `ad2b8822b`. Both QEMU fixtures matched the
reported device and inode against the real file through migration and
checked the PID and cgroup namespace boundaries. Each passed two consecutive
1,000-read batches with unchanged slab counts.

The verified archive is
`~/.local/state/vinix/section18-activity-cgroup-live/activity-cgroup-live.tar.zst`
with SHA-256
`ac22dfc57f09968758ddf72bcfb33447e32bc9cf241e09adbe22200419f996f1`.
It contains the kernel builds, guest workspaces, host tests and published app.

### Group CPU time qualification

The `f14dbc1f8` reader passed the AArch64 HVF and x86-64 TCG guests using
the retained cgroup-enabled kernels from the live count qualification. In
both guests, a descendant's CPU time remained in its own and its ancestor's
counters after the descendant exited. A cgroup namespace rooted in a real
group could still read its CPU time. The reader refused the global root's
placeholder and a same-device bind over `cpu.stat`.

The Activity desktop host suite passed 81 integration and 16 lifetime cases.
It covered substituted paths, invalid usage values, valid zero, both CPU
labels and all six desktop languages. Twenty-four live sampling and drawing
cycles retained zero bytes.

The post-commit hook built and published the AArch64 Activity Monitor app
from the same revision. The executable SHA-256 is
`74a0d44abcbdf77567867335f9401e87d2db9d2fd3d8eeff2f12b7f093a10523`.

The source patch, kernel digests, guest workspaces, host logs and published
app are in
`~/.local/state/vinix/section18-activity-group-cpu/activity-group-cpu.tar.zst`.
The archive SHA-256 is
`833a02ed8c8494f0e7dbb3c2e0e5e72fd1a4eb6104d48e0ab2f5a6e79ff14e67`.
The decoded archive matched every path, byte, type, mode and link target in
the evidence directory.

### Group user and system CPU time qualification

Revision `1602fe4b0` passed the `process-counts` fixture on AArch64 HVF and
x86-64 TCG using the retained cgroup-enabled `ad2b8822b` kernels. Both user
and system CPU time grew in a descendant and its ancestor and remained
readable after the descendant exited. The sum matched the total within
one microsecond. UID 1000 read both counters at its cgroup namespace root.
Both guests rejected the global root placeholder and a same-device bind over
`cpu.stat`.

All 13 reader, 81 Activity integration and 16 lifetime cases passed. The
desktop checks covered all six languages, measured zero, sub-centisecond
times, missing and malformed fields, and zero retained heap bytes over
24 live Groups refreshes.

The post-commit hook published the AArch64 build from `1602fe4b0`.
The host sync endpoint returned matching executable bytes and version
`1242166480 18441376`. The executable contains both new labels and has
SHA-256 `cde41d972e064ad6286620b761a01fb408baadb335ef956420938eaf96274236`.
Publication verification ended at the host sync endpoint.

The source patch, kernel pins, native logs, full guest workspaces and served
app are retained in `~/.local/state/vinix/section18-group-cpu-split.4wgKiZ`.
The verified sibling `.inventory.json` has SHA-256
`e7211755812bb72ed2e101ba4e67548e434d0979faf466fda1c8e763fcb436b8`.

### Group memory charge qualification

Revision `53fc96e6c` passed on AArch64 HVF and x86-64 TCG with the retained
kernels from the live count qualification. In each guest a descendant
committed 4 MiB of anonymous memory, and its charge and its ancestor's charge
grew and fell after exit. UID 1000 could read the snapshot at its real
cgroup namespace root. The reader refused a same-device bind substitute and
reused closed subscription slots across 129 sequential reads.

The native suite passed 81 integration and 16 lifetime cases, including
malformed snapshots, zero charges, both display labels and zero retained
bytes across 24 live Groups refreshes. The standard app hook published the
static AArch64 executable with SHA-256
`353678fb0205a3d0f6da0548d933911df83bc70242a2eaa366fc380979dfb074`.

The source patch, kernel digests, complete guest workspaces, host checks
and published app are in
`~/.local/state/vinix/section18-activity-group-memory/activity-group-memory.tar.zst`.
Its SHA-256 is `cbbbaf1ece98233bbde1dfee78bc60830cbbc6b39a18fce1cc860ec899e5c11e`.
The decoded archive matched the original bytes, paths, modes, types and
link targets.

### Group peak charged memory qualification

Revision `c4d4bae2f` passed `process-counts` on AArch64 HVF and x86-64 TCG
with fresh isolated kernels. On each guest a descendant committed 4 MiB
of anonymous memory. The leaf and ancestor peaks rose and stayed readable
after the current charge dropped on exit. The global root had no pressure
snapshot. UID 1000 could read its real namespace root peak. A same-device
bind over `resource.pressure` was refused, and two consecutive batches of
1,000 reads including pressure snapshots kept all slab classes flat. Both
architectures also passed the existing `pollasync` readiness regression.

All 14 reader, 81 Activity integration and 16 lifetime cases passed. The
desktop checks covered zero, older kernels, invalid values, verified identity,
all six desktop languages and zero retained bytes over 24 live refreshes.

The post-commit hook built and published the AArch64 application from
`c4d4bae2f`. The host package endpoint returned the exact binary and gave
version `3885143696 18442352`. The binary SHA-256 is
`24873d42297785c155fe8fa281e628adf7ac9d7e7abaa194eb7d5f619eb6afbf`.
The graphical guest also installed these exact bytes through the normal
sync service. [Live installation qualification](live-sync/README.md)

The source patch, kernel binaries, guest workspaces, native logs and
published application are in
`~/.local/state/vinix/section18-group-memory-peak.47dDdq`. The verified
sibling `.inventory.json` has SHA-256
`6b7a69d24eccc370590f2e0e98551eb5edd9b91b33595711554b7b6e6cf53cb4`.

### Group disk I/O qualification

Revision `b727dd448` passed on AArch64 HVF and x86-64 TCG with the retained
cgroup kernels from `ad2b8822b`. Each descendant read 4 KiB from one identified
disk and wrote 4 KiB to another. The descendant and its ancestor retained
both exact totals after exit. The host checked the stored marker and the
unchanged read disk. UID 1000 read the totals at its real group namespace
root. The reader distinguished an idle group from the global root and
refused a same-device bind over `io.stat`. Kernel slab classes stayed flat
across two consecutive batches of 1,000 count, identity and disk-stat reads.

The native desktop runner passed 81 integration and 16 lifetime cases,
including translated labels and zero retained bytes over 24 live Groups
refreshes. Three reader tests checked aggregation across the full 32-device
limit, malformed records, overflow and the descriptor's device identity.
The normal post-commit hook published the static AArch64 application with
SHA-256 `bdf974f2ab2c040b91cf24b822c061332f80843ef1da307fb7803fe7c6aaa2df`.

The retained archive includes the scoped patch, guest workspaces, host logs,
kernel digests and published application. It is at
`~/.local/state/vinix/section18-activity-group-disk/activity-group-disk.tar.zst`
with SHA-256 `44e1fc48a044d7e4403b709fd584c465702849580719dfe87d248e3cb3958600`.
The decoded archive matched the original bytes, paths, modes, types and
link targets.

### Group disk operation count qualification

Revision `a733a3ce5` passed the `process-counts` fixture on AArch64 HVF and
x86-64 TCG with the retained `ad2b8822b` kernels. The descendant and ancestor
each retained 4 KiB read, 4 KiB written, one completed read and one completed
write after the descendant exited. UID 1000 read the totals at its group
namespace root. Both guests also checked idle zeroes and same-device bind
refusal, and initiated their own shutdown.

The three native reader tests, 81 Activity integration cases and 16 heap
and lifetime cases passed. The Groups tests checked translated labels in
all six desktop languages and zero retained bytes across 24 live refreshes.
The standard post-commit publisher installed the static AArch64 build in
the host sync store. Its version marker `3500008717 18429608` matched the
read-back executable with SHA-256
`a14dff7f70482684a64f703fc06b2c4306fe81e74c870702b75ae32e23a9b192`.

The source patch, full guest workspaces, native logs and published app are
in `~/.local/state/vinix/section18-group-io-ops.GIDBVb`. The verified sibling
`.inventory.json` has SHA-256
`61ce4b224fec03ccdc958155a12e46a7b96f2603b1c4ff2d2fb51cc55d548870`.

### Group disk limit device qualification

Revision `6f76e8da0` passed on AArch64 HVF and x86-64 TCG with the retained
`ad2b8822b` cgroup kernels. Both guests saw the configured device count
change from 0 to 1 to 2 and back through 1 to 0. Two finite rates on one
device counted once. The parent kept one local device limit after the
descendant reached zero. Separate same-device binds over `io.max` and
`io.stat` were refused while the other control stayed readable, including
usage through the namespace-root detection path. UID 1000 read one limited
device at its real namespace root. Both guests kept slab classes flat over
two consecutive 1,000-read batches including a configured `io.max` and
initiated their own shutdown.

All 12 group reader, 81 Activity integration and 16 heap and lifetime cases
passed. The tests covered all six desktop languages, the new row in a narrow
scrolled Groups view and zero retained bytes over 24 refreshes. The standard
hook published the static AArch64 app from the feature revision. The host
package store served version marker `2621557967 18436640`, which matched the
served executable with SHA-256
`02c1e0cde7bca0055d00041ebfa459c43e7425c6701adb8887cfc762380dcca3`.
Publication verification ended at the host sync endpoint.

The source patch, kernel pins, guest workspaces, native logs and published
app are in `~/.local/state/vinix/section18-group-io-max.seiKzx`. The verified
sibling `.inventory.json` has SHA-256
`32f6de4ea916f11f82f35edf16aae8b1296bc91706ef2fed17be3460206197df`.

### Group pressure qualification

Revision `e8c865f6e` passed on AArch64 HVF and x86-64 TCG with the retained
cgroup kernels from `ad2b8822b`. In both guests, crossing and clearing
`memory.high` changed the memory state from normal to warning and back.
CPU throttle events increased from zero to seven on AArch64 and zero to
nine on x86-64. Disk throttle events increased from zero to one on both.
Both guests refused a same-device bind over the pressure file and let UID
1000 read a verified snapshot at its cgroup namespace root.

All 81 native integration cases and 16 lifetime cases passed. They covered
unavailable and malformed summaries, a measured zero, the critical label,
all six desktop languages and 24 Groups refreshes with no retained heap
allocations. The post-commit hook built and published the static AArch64 app
from the feature revision. Its SHA-256 is
`63283f3d04659daf08c3aedc4cda9abbbf02d039ddf0b2213cb9ae32d733f3d9`.

The guest and native logs, tested kernels and binaries, source patch and
published application are retained in
`~/.local/state/vinix/section18-activity-group-pressure.hAq32a`. The verified
sibling `.inventory.json` has SHA-256
`6101347352b0265016eeb2ed9cf28495f020b8ff7da86709be10a4615ec0b6a3`.

### Group CPU throttle time qualification

Revision `77a9703be` passed the `process-counts` fixture on AArch64 HVF and
x86-64 TCG with the retained `ad2b8822b` kernels. The verified counter grew
from zero to 670,334 and 748,719 microseconds, respectively, and remained
readable after the worker exited. The guests checked that the duration fit
the number of exhausted periods, that a real cgroup namespace root exposed
both CPU counters, and that the reader refused a same-device bind over
`cpu.stat` and the global root placeholder.

Both native controller test files, 81 Activity integration cases and 16
lifetime cases passed. The Groups fixture covered measured zero, very short
intervals, an older `cpu.stat` without the field, malformed counters and
all six translated labels. Sampling and drawing over 24 refreshes retained
zero bytes. The post-commit hook published the static AArch64 executable
with SHA-256 `76dd3325d2eabb47d9d03b5cd1c80eff5bbe9a2a195b62b5daf866243e8e04da`.

The guest workspaces, retained kernel digests, native logs, source patch and
published executable are in
`~/.local/state/vinix/section18-activity-group-throttle.2mzWFF`. The verified
sibling `.inventory.json` has SHA-256
`d84b3c190763ea0767d467ffebc037ea5f12362729f84c28d5180e07996360be`.

### Group CPU quota and period qualification

Revision `2289cb8b5` passed the `process-counts` fixture on AArch64 HVF
and x86-64 TCG with the retained `ad2b8822b` kernels. The reader reported a
quota of 1,000 microseconds in a 100,000-microsecond period, then an unlimited
quota with a 250,000-microsecond period. The fixture rejected a same-device bind over
`cpu.max`, checked the real cgroup namespace root and skipped the global
root placeholder.

Both native controller test files, 81 Activity integration cases and 16
lifetime cases passed. The Groups tests covered finite, unlimited, missing
and malformed controls, kept valid throttle data when `cpu.max` was
unavailable, and checked the two labels in all six desktop languages.
Repeated Groups refreshes retained zero heap bytes. The post-commit hook
published the static AArch64 application with SHA-256
`38eb232349384d022df708ba0ed29e74331b5acf0d7f819d3d8e8579fadd4cd4`.

The source patch, guest workspace, native logs, retained kernel pins and
published executable are in
`~/.local/state/vinix/section18-activity-group-cpu-max.tpxmOQ`. The verified
sibling `.inventory.json` has SHA-256
`da01813894a79bfb03170c6bcf9372520e14cb674008458df924f67207d98000`.

The x86-64 replay used a private APFS RAM disk for build scratch after the
host volume ran out of space during ISO assembly. The compiled guest fixture,
logs and input pins are in
`~/.local/state/vinix/section18-activity-group-cpu-max-x86.CdibmW`. The runner
discarded passing boot media with `--failures-only`. The verified sibling
`.inventory.json` has SHA-256
`c5112704d46bebb1862c3d5d1e84aa102f15b23251223d49e03c99c523e9a691`.

### Group CPU periods elapsed qualification

Revision `43d33859b` passed `process-counts` on AArch64 HVF and x86-64 TCG
with the retained kernels from the peak-memory qualification. Both guests
read zero in a fresh group. The finite leaf advanced to six and eight
periods, respectively, and both unlimited ancestors advanced. The leaf
kept its count after worker exit and reconfiguration. UID 1000 could read
the count at its cgroup namespace root. Both guests refused the global
root placeholder and a same-device bind over `cpu.stat`.

All 15 native reader cases, 81 desktop integration cases and 16 lifetime
cases passed. The desktop checked the elapsed count in a narrow Groups
view and all six languages. The parser covered missing, malformed,
incomplete, duplicate and overflowing fields. Repeated Groups sampling
and drawing retained zero heap bytes.

The normal hook published the AArch64 binary with SHA-256
`d04cbe2e08405337914f012844792dbcc5ead2cca29c1adc058d652734527ef6`.
The [live install fixture](live-sync/README.md) verified that the graphical
guest installed the exact binary with version `4085507745 18443456` after
entering graphics mode and then shut down from the guest.

The source patch, kernel pins, guest workspaces, published application and
logs are in `~/.local/state/vinix/section18-cpu-periods.iqz3pH`. The verified
sibling `.inventory.json` has SHA-256
`bdf1d3d18ae8c77608cc29797a214f50811a4f89c892ab6974b2a7320e450d2f`.

### Group memory limit and event qualification

Revision `297b85870` passed on AArch64 HVF and x86-64 TCG with the pinned
`ad2b8822b` kernels. The guest ran a worker across `memory.high`, then
verified the kernel killed it after a cut to `memory.max`. It checked the
finite and unlimited settings, the separate counters and preservation of
events after restoring unlimited settings. The leaf's hard-limit event
left the ancestor's counter at its previous value. UID 1000 read the
controls at a real cgroup namespace root, and the reader refused a
same-device bind over the shared pressure file.

The native suite passed 81 integration and 16 lifetime and heap checks,
including all six desktop languages, malformed and substituted control
data, and zero retained bytes over 24 Groups refreshes. The standard
hook published the static AArch64 Activity Monitor binary with SHA-256
`5c5b85cd0dc21235100eb1de760b7e47ad20516b921574030b6c986cb583d2f5`.

The source patch, kernel and binary pins, guest evidence and native logs
are in `~/.local/state/vinix/section18-group-mem.iZeVyO`. The verified
sibling inventory has SHA-256
`04df5d7a871c5923506f4f1d53f6003d6a1b166a2af96cb1718b58e7d0110d85`.

### Group memory OOM qualification

Revision `db6f54c63` passed on AArch64 HVF and x86-64 TCG with the retained
`ad2b8822b` cgroup kernels. Both guests measured zero events and targets
before enforcement. A single process killed by the leaf limit left one
event and one target after exit and limit reset, with zeroes at the
ancestor. With `memory.oom.group=1`, one event selected two processes.
The global root showed unavailable counters, UID 1000 could read its real
namespace root and the reader refused a same-device bind. Two consecutive
1,000-read batches including `memory.events` kept slab classes flat. Both
guests shut down on their own.

All eight group reader cases, 81 Activity integration cases and 16 heap and
lifetime cases passed. The tests checked both labels in all six desktop
languages, a narrow scrolled Groups view and zero retained bytes over 24
Groups refreshes. The standard hook published the static AArch64 app from
the feature revision. The version marker `2940842753 18431176` matched the
checksum of the executable served by the host package store. The
read-back binary has SHA-256
`f8e6e7bc0648edadc8a43cec7c9ef69b11104d68f3a01eb7f3bbff268a691d36`.
Publication verification ended at the host sync endpoint.

The source patch, kernel pins, guest workspaces, native logs and published
app are in `~/.local/state/vinix/section18-group-oom.e3gE9k`. The verified
sibling `.inventory.json` has SHA-256
`a40d012a87e1afa8af257bb46ae99a6670482383dae18eec8cb6410caca23ef6`.

### Group OOM policy qualification

Revision `8cc198f99` passed on AArch64 HVF and x86-64 TCG with the retained
`ad2b8822b` cgroup kernels. Both guests read the default `0` policy and
confirmed an invalid write preserved it. The default policy recorded one
event and one target for the leaf workload. With policy `1`, one event
selected both processes. Restoring `0` kept those counters. The reader
refused same-device binds over either OOM control while the other remained
readable. The global root had no setting and UID 1000 read policy `1` at its
real namespace root. Two consecutive 1,000-read batches including both OOM
controls kept slab classes flat. Both guests initiated their shutdown.

All nine group reader cases, 81 Activity integration cases and 16 heap and
lifetime cases passed. The tests covered the label and both values in six
desktop languages, narrow and empty Groups layouts, and zero retained
bytes over 24 Groups refreshes. The standard hook published the static
AArch64 app from the feature revision. The host package store's version
marker `1447360500 18433448` matched the served executable, with SHA-256
`e6fbf2176d82a4bd7406d58bf6cc0e7b2b7193ed94ea50c1280b2c3d6781b378`.
Publication verification ended at the host sync endpoint.

The source patch, kernel pins, guest workspaces, native logs and published
app are in `~/.local/state/vinix/section18-group-oom-policy.NcLeOl`. The
verified sibling `.inventory.json` has SHA-256
`45a91503750c985beaf2c849b284ea897b456781029bedbe59ad8f0bd81d793a`.

### Group swap qualification

Revision `c8e262fc1` passed the `process-counts` fixture on AArch64 HVF
and x86-64 TCG with the retained `ad2b8822b` kernels. A 256 KiB pageout
charged the leaf and its ancestor. Unmapping released both charges.
The fixtures verified zero, finite and unlimited local limits, refused
separate same-device binds over both files, skipped the global root scan
and allowed UID 1000 to read the real group at its namespace root.

All 81 native integration and 16 lifetime and heap cases passed, including
the six desktop languages and zero retained bytes across 24 Groups
refreshes. After the host linker ran out of disk space, the last two heap
suites passed with the same build flags on private RAM-backed scratch.

The post-commit hook built the static AArch64 app. The guest-sync store
ran out of disk space during the first two copies. Once space recovered,
the standard publisher built revision `fd618d0c2` and replaced the host
store executable and version marker. A loopback production package server
returned the exact binary and its matching checksum marker. This verified
the host publication and download endpoints.

The original candidate, published executable and publication checks are
in `~/.local/state/vinix/section18-activity-swap-publication.tut86w`. Both
compressed executables restored byte for byte. The verified sibling
`.inventory.json` has SHA-256
`d6e798a3671ded1f8609d36020e027f61614e47758807c8410079988a5cf5cd3`.

The tested source, guest fixture binaries and logs are retained in
`~/.local/state/vinix/section18-activity-group-swap.YOP7hA`. The verified
sibling `.inventory.json` has SHA-256
`c141ef67c865b7ea5b2d37d68a76e8cfae8bdb93295a9c96e09e91a165c72c08`.

### Group swap limit denials qualification

Revision `f90dcd161` passed `process-counts` on AArch64 HVF and x86-64 TCG
with the retained kernels from the peak-memory qualification. Both guests
read zero before the swap workload. With one limit set to zero at a time,
the leaf and ancestor each kept 16 denials on AArch64 and 64 on x86-64.
The counts survived worker exit, limit changes and a subsequent successful
pageout. Both guests refused a same-device bind over `resource.pressure`
and let UID 1000 read the counter at its cgroup namespace root.

All 16 native reader cases, 81 desktop integration cases and 16 lifetime
and heap cases passed. The desktop checks covered zero, missing and
unverified counters, all six languages at the narrow Groups width and
zero retained heap bytes across 24 sampling and drawing cycles.

The normal post-commit hook published the AArch64 app with SHA-256
`bf85be4175b8c80a5d535a5e2377ddeaf7b710a88f71b90513232d0a9d24e176`.
The [live install fixture](live-sync/README.md) verified installation of
that exact binary and version `1610409346 18444376` after the guest entered
graphics mode. It also verified root ownership, executable mode, the
original desktop checksum and guest shutdown.

The tested source patch, kernel pins, guest workspaces, published app and
logs are in `~/.local/state/vinix/section18-group-swap-denials.tetpzU`.
The verified sibling `.inventory.json` has SHA-256
`4035a02017ec8d049b6e149db5bebec44be4f5b9a79f99e1a7774deafa5b609f`.

### Group descendant count qualification

Revision `64b21948c` passed `process-counts` on AArch64 HVF and x86-64 TCG
with the retained peak-memory kernels. Creating and removing an empty
nested group changed the leaf count from zero to one and back. The
ancestor and global root tracked the same changes. Both guests let UID
1000 read its cgroup namespace root, refused a same-device bind over
`cgroup.stat` and kept slab classes flat during repeated topology reads.

The native suite passed 16 reader, 81 integration and 16 lifetime and
heap checks. It checked zero, unavailable and malformed group totals,
all six desktop languages at the narrow Groups width, and zero retained
heap bytes over 24 Groups sampling and drawing cycles.

The normal hook published the exact feature build with version
`1485130876 18445352` and SHA-256
`8415445a6ea7a329a2082217fce27298cad8c891fb764e901f9c44088a8b0194`.
The [live install fixture](live-sync/README.md) verified that the AArch64
graphics guest installed those exact bytes with root ownership and
executable mode. The packaged desktop kept its checksum, and QMP recorded
guest-initiated shutdown.

The verified archive contains the tested source patch, input checksums,
native logs, guest workspaces and published binary. It is
`~/.local/state/vinix/section18-group-descendants.RzBgyF.tar.gz` with
SHA-256 `e3c19c1d1a6418f99dbc19b5f03be35aaa3da533e7063528eaf21d5111631784`.

### Group topology limits qualification

Revision `55f2d56ba` passed the complete `process-counts` fixture with the
retained peak-memory kernels on AArch64 HVF and x86-64 TCG. Both guests
read zero, finite and unlimited values. Zero limits at the leaf and tighter
limits at an ancestor blocked group creation. Relaxing each limit admitted
the same creation. UID 1000 read both controls at its cgroup namespace root.
Each same-device bind was refused while the other control remained readable.
Two consecutive batches of 1,000 reads kept the measured slab classes flat.

The native suites passed 16 reader, 81 integration and 16 lifetime and
heap checks. They covered zero, unlimited and unavailable values, malformed
controls, and all six desktop languages in the narrow Groups layout.
Repeated Groups sampling and drawing retained zero heap bytes.

The standard hook published version `304210410 18447512` with SHA-256
`5326bfeec8a86fd32f52046e72f36f2b5190626bb1d2d49fc324a7500561599d`.
The [live install fixture](live-sync/README.md) verified that the AArch64
graphics guest installed the exact executable and version with the expected
ownership and mode. The packaged desktop kept its checksum, and QMP recorded
guest-initiated shutdown.

The verified archive contains the source patch, input pins, native logs,
guest workspaces and published executable. It is
`~/.local/state/vinix/section18-group-topology-limits.zJRAxU.tar.gz` with
SHA-256 `a24d6d06518373638677cede5da53d8989bf3f40503bb5663c13c3b698dcf8e2`.

### Group local freeze qualification

Revision `1a26a7711` passed the complete `process-counts` fixture with
the retained peak-memory kernels on AArch64 HVF and x86-64 TCG. The guests
read the local setting through freeze and thaw, including a descendant
that read off while its ancestor froze it. Both refused a same-device
bind over `cgroup.freeze`, verified UID 1000 read access at its cgroup
namespace root, and included the control in two consecutive 1,000-read
batches with flat slab counts.

All 16 native reader, 81 integration and 16 lifetime and heap checks
passed. The Groups tests covered on, off, unavailable, malformed values
and symlink refusal. They also checked all six desktop languages at the
narrow width and measured zero retained bytes across repeated Groups
sampling and drawing.

The standard hook published version `880802796 18449280` with SHA-256
`f124aa03843311181c0a31532ccfb3c4609570eea0dad1707c2abfb3b03a5b74`.
The [live install fixture](live-sync/README.md) verified that an AArch64
graphics guest installed the exact executable and version with the expected
ownership and mode. The packaged desktop kept its checksum, and QMP recorded
guest-initiated shutdown.

The verified archive contains the source patch, input pins, native logs,
guest workspaces and published executable. It is
`~/.local/state/vinix/section18-group-freeze.pmUStB.tar.gz` with SHA-256
`8c9300de520285c6e8ee23fc84c025acc0b763c2a37afe2c6049eb531c6e3565`.

### Group task and limit qualification

Revision `d1e72787d` passed with the retained cgroup kernels from
`ad2b8822b` in AArch64 HVF and x86-64 TCG guests. Both guests measured
hierarchical task counts through migration and thread exit, read finite,
zero and unlimited limits, and refused separate same-device binds over
the task and limit files. UID 1000 read the controls at a real group
namespace root. Two consecutive 1,000-read batches kept all kernel slab
classes flat on each architecture.

The native desktop runner passed all 81 integration and 16 lifetime
cases. It checked missing, malformed and replaced controls, all six
desktop languages, and zero retained bytes across 24 Groups refreshes.
The standard hook published the static AArch64 Activity Monitor binary
with SHA-256
`bec7376a1cc8cc588c1e2576577ac74505a8ef68cb57a6e42bf747be9dd5c80b`.

The source patch, tested kernels, guest workspaces, native logs and
published binary are retained in
`~/.local/state/vinix/section18-activity-group-tasks.ws6QQx`.
The verified sibling `.inventory.json` has SHA-256
`36f599148659202d741c1e6ea3be81348f3a906385494db1ac8b983175fe2787`.

### Group task peak and denial qualification

Revision `06b39eb3b` passed on AArch64 HVF and x86-64 TCG with the
pinned `ad2b8822b` kernels. A blocked descendant admission raised the
limiting ancestor's counter. The descendant's counter stayed at zero.
Both guests verified a retained peak after migration and exit, rejected
same-device binds over all four task controls, and read their namespace
root as UID 1000. Two consecutive 1,000-read batches left all slab classes
unchanged on each architecture.

The 81 native integration and 16 lifetime and heap checks passed,
including all six desktop languages and zero retained bytes across
24 Groups refreshes. The commit hook published the static AArch64 app
with SHA-256
`68be0e384ff26d52ce5f8a8fecdf9fd26ca2f71b38dbf4a25e6e8c3ce30217a6`.

The source patch, kernel and test binary pins, published app, and logs
are in `~/.local/state/vinix/section18-group-denials.QuPOl4`.
The verified sibling `.inventory.json` has SHA-256
`247f3d45b18236666995c930110a8532247079ea98850a1cc45b97ce1685e86e`.

### Activity heap fixtures

Revision `844c97f4b` gives the Startup Apps and preference heap fixtures
explicit ownership of their test objects. The earlier generated C put two
3,752-byte Startup Apps models on the heap per iteration and one 115,384-byte
Activity app object per fixture instance. The measured retention matched
those allocations. The fixtures now release each object after closing its
internal state.

The stock host runner passed all 77 integration cases, four Activity lifetime
cases, six Resources and Startup Apps heap cases, and five preferences and
history heap cases. The formerly failing cases retained zero bytes with their
original assertions and iteration counts.

The post-commit hook rebuilt the static AArch64 app and published it to the
guest-sync store. The executable, generated baseline C, logs, and test patch
are under `~/.local/state/vinix/activity-memory-20261201.mRbMCj`. The checked
inventory receipt beside that directory has SHA-256
`a4948b7f5fdcde9bc6572d2b236d4b854b801172717c1e87329d2cab324eadf8`.

## Private resource history

**Keep resource history** opts the account into retaining up to 60 aggregate
CPU, memory, disk and network samples across app launches. The Activity Monitor
window checkpoints its live samples every 15 seconds and on a normal close.
While the app is closed, the signed-in account's session broker records one
aggregate sample every 15 seconds. An existing history opt-in also enables
this collection. The broker stops at session shutdown. **Stop keeping history**
removes the archive and stops recording. **Clear history** removes the saved
points and keeps the opt-in active.

The broker skips its checkpoint when a window holds the history writer lock.
A newly opened window retries if it encounters an active checkpoint. Chart
restore requires a sample no more than five minutes old. Rates use fresh
cumulative counters after a writer handoff, and an explicit gap separates
the new samples from the prior ones.

`desktop/tools/test-activity.sh` includes `tests/activity_resource_history_test.v`.
It checks bounded numeric records, expiry, chart gaps, opt-in and clear/disable,
owner-only file modes, alias refusal and a second app instance's inability to
overwrite an active writer's archive. The archive uses a mode 0700
`.vinix-activity-history` directory in the owning account's home. Its binary
`samples.v1` file is mode 0600.

The collector tests exercise opt-in and disable, writer handoff, all six
aggregate counters, expiry, and clock rollback. Run the heap check with
the production collector and ownership rules.

```sh
v -cc clang -gc none -manualfree -d track_heap -stats desktop/activityhistory/collector_test.v
```

The closed-history QEMU fixture starts `vinix-session` under UID 1000, opts in
to the same archive format, receives two actual CPU and memory checkpoints,
and closes the session control channel to verify broker shutdown.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/activity-monitor/closed-history/run.v \
  --arch aarch64 --kernel /path/to/vinix --state-dir /path/to/new-state
```

Use `--arch x86_64` with a matching kernel for the other guest.

### Closed-window collection qualification

Revision `e13838a87` passed on AArch64 HVF and x86-64 TCG. Both guests ran the
session broker as UID 1000 and verified opt-in, two real CPU and memory
checkpoints, and shutdown after closing the inherited control channel.
The headless desktop passed 77 integration cases and 15 lifetime and heap
cases. The collector's 64-write heap check retained zero bytes, and its two
functional cases passed with AddressSanitizer and UndefinedBehaviorSanitizer.
The native service build and cache check passed, along with three broker
lifecycle and five broker heap cases. The standard post-commit hook
published a static AArch64 Activity executable to the guest-sync store.

The complete guest workspaces, host test logs, source patch and kernel
digests are under `~/.local/state/vinix/section18-activity-closed-history`.
The checked `closed-history-proof.tar.gz` matched the original workspace
and has SHA-256 `e671f80e9b65323ca340e3c346385a2a3736dafc819849c61252536d63405969`.
The adjacent publication log and executable identity record the app build.

### Initial history support qualification

The headless desktop stage passed all 74 Activity cases and three lifetime
cases with source base `d57ed7705` and this change applied. The checkpoint
test retained zero bytes over 24 writes and reads. The Startup Apps memory
test retained 375,200 bytes. Three preference lifetime cases also retained
one compiler-allocated `ActivityApp` per fixture before and after this change.
Each retained app grew from 115,240 to 115,280 bytes with the inline archive
state. The logs are under `~/.local/state/vinix/activity-resource-history-v1`.

## Process history qualification

Isolated aarch64 and x86-64 builds from `0ecab55c7` with this Activity Monitor
change passed the process-table fixture in QEMU. The host ran 70 Activity
Monitor tests and three lifetime tests successfully. The full host runner
reported a Startup Apps allocation failure. The same test retained
375,200 bytes on the unmodified revision and with this change.

The retained kernels, guests and logs are in
`/Users/alex/code/vinix-artifacts/section18-activity-20261201`. The SHA-256 of
the checked `SHA256SUMS` manifest is
`9e35fc5572f246790592146ee7a688aaeb647bb9f1755ca92ac4b2eae30b892d`.

`metrics.c` checks advancing machine and per-core CPU counters, regular-file and
positioned logical I/O accounting, and INET UDP loopback payload counters.
`/proc/stat` uses USER_HZ=100. `/proc/activity_io` reports completed physical disk
bytes and INET payload bytes, including loopback and excluding Unix sockets and
protocol overhead. `/proc/<pid>/io` uses rchar/wchar for logical regular-file
bytes, read_bytes/write_bytes for physical I/O attributed to the submitting
thread, and net_recv_bytes/net_send_bytes for payload. Background writeback is
not assigned to the original writer. Physical completion accounting covers
AHCI, NVMe, ATA, VirtIO and Apple ANS storage.

The allocation allowlist records two Apple SMC device objects and two Resource
registrations: the existing battery and the new battery-power device. They are
created once and retained by their global pointers and devtmpfs for the kernel's
lifetime; repeated reads do not create devices. The installed V compiler also
reports allocation categories missing from the repository's older allowlist and
its x86 warning-only source scan has pre-existing import/interface errors. A
baseline comparison must distinguish those from new allocation sites rather
than accepting all warnings. The complete ARM scan introduces only the owned
battery-power object and registration; the new polling Text builders remain on
the stack. The guest regression measures every monitored procfs path directly.
