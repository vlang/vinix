# Live cgroup process counts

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
After warming the read path and waiting for the reader grace period, it requires
unchanged `/proc/slabinfo` across two consecutive batches of 1,000 reads of the
same descriptor.
