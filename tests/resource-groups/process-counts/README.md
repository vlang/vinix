# Live cgroup process counts and CPU time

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

The fixture also exercises Activity Monitor's cgroup CPU reader on the real
controller files. A workload in a descendant runs and exits. Its measured CPU
time remains in the ancestor and descendant counters. A cgroup namespace root
can read its group's CPU time. The global root's placeholder and a same-device
bind over `cpu.stat` are refused.

After warming the read path and waiting for the reader grace period, it requires
unchanged `/proc/slabinfo` across two consecutive batches of 1,000 count and
identity reads through retained descriptors.
