# Live cgroup process counts and resource totals

Build both production kernels in isolated worktrees. From the checkout root,
run the guest with a fresh state directory for each architecture.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/resource-groups/process-counts/run.v \
  --arch aarch64 --kernel /path/to/arm/kernel/bin/vinix --state-dir /external/cgroup-counts-arm
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/resource-groups/process-counts/run.v \
  --arch x86_64 --kernel /path/to/x86/kernel/bin/vinix --state-dir /external/cgroup-counts-x86
```

The fixture mounts a fresh hierarchy and verifies root, direct and descendant
counts through fork, migration, a quota denial, and an unreaped child exit. It
compares a multithreaded process with `pids.current`, checks offset reads and
file mode, and exercises PID and cgroup namespaces using inherited descriptors.
It matches `/proc/PID/cgroup_identity` against the count file's device and inode
before and after migration and checks the namespace-relative view and refusal
for an outside process.

The topology reader follows the count of descendant groups at the global root,
an ancestor and a leaf as an empty nested group is created and removed. The
fixture checks ordinary access at a cgroup namespace root and refusal of a
same-device bind over `cgroup.stat`. The repeated kernel slab tests include
reads of the topology file.

The fixture verifies zero, finite and unlimited topology controls. It checks
that stricter limits at a leaf or ancestor block directory creation and that
relaxing the limit admits it. UID 1000 reads both settings at its group
namespace root. A same-device bind over either control leaves the verified
sibling readable, and repeated slab checks include both controls.

The freezer check reads the local setting before freezing, while an
ancestor freezes the group, after a direct freeze, and after thawing. It
refuses a same-device bind over `cgroup.freeze`, verifies ordinary UID
access at the namespace root, and includes the control in the slab checks.

The Activity Monitor task reader follows hierarchical counts through migration
and thread exit. The checks cover finite, zero and unlimited configured
limits, peak retention after migration and exit, and quota denials charged
to the rejecting group. The fixture attempts admission into a descendant
of a full group and checks that the ancestor receives the event. It
exercises the skipped global root and read access at UID 1000's real
namespace root. Each same-device bind over one of the four task controls
is refused while the verified siblings remain readable.

The fixture also exercises Activity Monitor's cgroup CPU reader on the real
controller files. A workload in a descendant runs and exits. Its measured CPU
time remains in the ancestor and descendant counters. The user and system
components both increase and match the total to microsecond precision. UID
1000 can read the split at its cgroup namespace root. The global root's
placeholder and a same-device bind over `cpu.stat` are refused.
The elapsed period count starts at zero in a fresh group, advances during
the finite-quota workload, and survives worker exit and reconfiguration to
an unlimited quota. UID 1000 can also read this count at its namespace root.

The memory check commits 4 MiB of anonymous memory in a descendant and reads
Activity Monitor's pressure snapshot from the descendant and its ancestor.
It checks growth and reclamation after exit, reuse of closed pressure
subscriptions, refusal of a same-device bind over `resource.pressure` and
ordinary-UID read access at a real cgroup namespace root. The same snapshot
shows that both peaks grow and remain after the current charge falls. It
checks that the ordinary namespace member can still read its group's peak.

The same Activity Monitor reader checks the pressure summary, local memory
threshold and limit, and both memory event counts. The workload crosses
`memory.high`, raises its counter and reaches warning pressure. Clearing
the threshold returns it to normal. Lowering its hard limit kills the
fixture worker, raises the group's limit counter and leaves the ancestor's
counter at its prior value. Clearing the limit retains the cumulative
events. The CPU and disk workloads exceed configured quotas and raise their
event counts. UID 1000 reads the group's controls at its namespace root.

The OOM checks confirm that the verified reader reports zeroes before
enforcement. A single process killed by the leaf limit leaves one event
and one target in the leaf while the ancestor's counts stay zero. With
`memory.oom.group=1`, one event selects two processes in another group.
The fixture checks that the global root reports unavailable counters,
UID 1000 can read the counters at its real namespace root and the reader
refuses a same-device bind over `memory.events`.

The policy checks read `memory.oom.group` through the Activity Monitor reader
before and after changing it from `0` to `1` and back. An invalid write leaves
the original policy readable. Restoring `0` preserves the earlier OOM counts.
Binding over either OOM control leaves the other available. The global root
reports no policy, and UID 1000 reads the whole-group setting at its real
namespace root.

For swap accounting, the reader checks that a descendant's pageout attempts
charge denials to the leaf with a zero local limit and to the ancestor with
a zero ancestor limit. Both counters remain after exit and reconfiguration.
The fixture refuses a same-device bind over the pressure snapshot and lets
UID 1000 read its group's denials at a real cgroup namespace root.

The I/O check adds two disposable, identified block disks. A descendant
completes one 4 KiB read and one 4 KiB write on different disks. The reader
verifies both byte totals and both operation counts in its own and its
ancestor's `io.stat` after exit. The fixture verifies the written bytes on
the host and checks that the read disk stayed unchanged. It also exercises
zero I/O on an idle group, the unsupported global root, the real namespace
root as UID 1000 and refusal of a same-device bind over `io.stat`.

The verified `io.max` reader counts local limit devices and identifies the
finite rate types in one snapshot. The fixture checks byte-only and both rates
on one device, both kinds across two devices, operation-only on one device
and none. The descendant reaches zero while its parent keeps a configured
operation rate. Separate same-device binds over `io.max` and `io.stat` leave
the other file readable, including disk usage through the namespace-root
detection path. UID 1000 can read the configured count and rate types at its
real namespace root.

After warming the read path and waiting for the reader grace period, it requires
unchanged `/proc/slabinfo` across two consecutive batches of 1,000 count,
identity, task control, `memory.events`, `memory.oom.group`, pressure snapshot,
and nonempty disk usage and limit reads through retained descriptors.
