# Native crun OCI lifecycle

Prepare a root-relative overlay from signed Alpine packages for `crun`, musl,
libcap, json-c and libseccomp. Preserve the runtime's library files and aliases.
The [fixture](oci/config.json) runs a static V executable from a minimal OCI
root with `noNewPrivileges` and a read-only root filesystem. The runner boots
a disposable VM with networking disabled and uses crun's standard root pivot.

```sh
v -cc cc -path '@vlib|@vmodules|tests/hardware-platform' run \
  tests/development/oci/run.v "$AARCH64_KERNEL" "$CRUN_OVERLAY" "$STATE"
```

Pass a fresh state directory. The runner defaults to `aarch64-linux-musl-gcc`
for the probe. Set `VINIX_OCI_ARCH=x86_64` and supply the matching kernel and
overlay to use `x86_64-linux-musl-gcc`. `OCI_AARCH64_CC` and `OCI_X86_64_CC`
select compatible cross-compilers. The kernel setup follows the
[hardware test prerequisites](../hardware-platform/README.md).

## 2 December 2026 AArch64 qualification

Alpine `crun` 1.31, upstream revision `a84965e1278d08d6c75d5b8a41a3e72a7a11fa5b`,
passed on AArch64 Vinix under QEMU 11.1.3 HVF. The same runtime, configuration
and static probe passed on Ubuntu Linux `6.8.0-147-generic` with an ext4 root.
Seven Alpine 3.24 package signatures and signed payload SHA-256s verified
before extraction. The dynamic `crun` executable SHA-256 was
`65c128325204991ae00278c5690cce58832f7b6d1418d93467677bb30c4981cb`.

The rootful test runs the runtime and container process as UID/GID 0. It mounts
cgroup v2 for runtime discovery and selects `--cgroup-manager=disabled` for
this bundle without resource limits. The bundle requests separate mount, PID,
UTS, IPC and network namespaces. The payload independently observed PID 1,
the container hostname, absence of an outer-guest file, and `EROFS` when
creating a file under the container root. The [namespace profile](#network-and-ipc-namespace-qualification)
checks abstract Unix sockets and POSIX queues independently. [crun options](https://github.com/containers/crun/blob/1.31/crun.1.md)

On both kernels, `create` returned success, `state` reported `created`, and
explicit `delete --force` removed the created state directory. `run` executed
the probe to completion and retired its own state. A subsequent `state` query
failed and the path was absent. The [PID limit profile](#cgroup-v2-pid-limit-qualification)
exercises the cgroupfs manager. Rootless execution, additional security policy
and orchestration remain separate qualification gates.

The Vinix kernel was built from `2d8498bed484a49c0c51db36a5b56cbceb31c758`
with SHA-256 `11f43c9d5b68a5f0a85076d40484e15d8056690c1f86ce09fe6a3c731ea6a735`.
Extraction from the Vinix boot image matched the kernel and initramfs inputs.
Readback from the immutable Linux ext4 input matched the fixture's `crun`,
probe and configuration bytes. The earlier controls recorded crun's refusal
when the outer cgroup filesystem was missing and Linux's `EINVAL` for a root
pivot from its special initial rootfs.

The 44-file evidence bundle at
`/Users/alex/.local/state/vinix/section17-crun-aarch64-20261202` retains
the signed packages, source pins, common OCI bundle, boot inputs, transcripts
and controls. `SHA256SUMS` passed in full with manifest SHA-256
`50d2b4852108de36e10c26cc6de1548fcc7dae0cae6035a058e69932fc5bee89`.
Decoding the compressed images reproduced the original file digests.

## 2 December 2026 x86-64 qualification

The same rootful bundle and isolation checks passed with Alpine `crun` 1.31
on x86-64 Vinix under QEMU 11.1.3 TCG. All five x86-64 APK signatures and
signed payload SHA-256s verified before extraction. The runtime ELF SHA-256
was `aa767f830ba3d649188363ba6e1be6391c21399df6d1af2cdb11ea481cf93692`.
The controller observed `created`, removal after explicit delete, a successful
`run` with the four payload checks above, and automatic state retirement.
The extended runner also passed a fresh AArch64 replay and refused an invalid
architecture and a mismatched overlay before creating test state.

The passing TCG launch used 2 GiB RAM and the release kernel from
`4c53fc9c383982d78a559a64872101225b9cdec4`, SHA-256
`e74b2e9b8822074e3fe00f4c7b545bbed409d75abc96ffdecd5b27ef7854bdf2`.
Earlier serial-only attempts captured initramfs unpacking. The x86-64
fixture init now directs its output to COM1. The container probe keeps the
runtime's captured standard streams. ISO extraction verified the embedded
kernel, crun, init, probe, and OCI configuration.

The 71-file evidence bundle at
`/Users/alex/.local/state/vinix/section17-crun-x86-20261202` retains the
signed packages, complete boot and firmware inputs, initramfs, logs and
controls. `SHA256SUMS` passed in full with manifest SHA-256
`f32c431c63e3fbe9d89c3c87d57eb367ab6bf7af41ccc9deda4920f93e560bf6`.
The restored passing ISO SHA-256 was
`a676685c18878ace228d6ae839c41d35a504e338a4f6609acc62846e937ac1d5`.

## AArch64 rootless attempt

Set `VINIX_OCI_ROOTLESS=1` to select the [rootless bundle](oci/rootless-config.json)
with the same runner and signed AArch64 overlay. The guest prepares mode-0700
directories owned by UID/GID 1000 for its OCI home and runtime state. It clears
supplementary groups and verifies that the runtime starts with real and
effective UID/GID 1000. The bundle requests a user namespace mapping its UID
and GID 0 to guest UID and GID 1000, with one ID in each map. Cgroup limits
remain disabled. The acceptance checks add process IDs and the exact UID/GID
maps to the existing lifecycle and isolation checks.

On 2 December 2026 the signed AArch64 `crun` 1.31 ELF exited with status 1 on
Vinix for both `--version` and `create`. Both commands reported
`Failed to re-execute libcrun via memory file descriptor` before OCI namespace
setup. This runtime diagnostic establishes the failing stage. The kernel
error code and syscall responsible remain unverified.

The same ELF, static probe and bundle passed version, create, state, explicit
delete, run and cleanup on Ubuntu Linux `6.8.0-147-generic` booted from ext4.
The probe verified UID/GID 0 inside, both `0 1000 1` kernel mappings, PID 1,
its isolated hostname, an absent outer-guest file, and `EROFS` on root writes.
Both hosts used their default security policy. The fixture invokes the signed
runtime in regular executable mode and maps only the ordinary guest IDs.
Fresh rootful replays passed on both architectures. An invalid rootless
option failed before staging.

The 62-file bundle at
`/Users/alex/.local/state/vinix/section17-crun-rootless-aarch64-20261202`
retains signed packages, both boot inputs, fixture sources and transcripts.
Image readback matched the signed `crun`, probe, init and OCI configuration
on both guests. `SHA256SUMS` passed in full with manifest SHA-256
`83994002e3fe89a318349cd9d6d0c53f66abe511df39a7dd7bbd384c019cee66`.

## Cgroup v2 PID limit qualification

Set `VINIX_OCI_PIDS=1` on the command above to select the rootful
[PID limit bundle](oci/pids-config.json). The bundle sets
`linux.resources.pids.limit` to two tasks under `/vinix-oci-limit`. Crun
uses its standard `cgroupfs` manager to create, configure and remove the
group. [OCI PID limit specification](https://github.com/opencontainers/runtime-spec/blob/v1.1.0/config-linux.md#pids) · [crun options](https://github.com/containers/crun/blob/1.31/crun.1.md)

After `create`, the guest checks `pids.max=2`, `pids.current=1` and that
`cgroup.procs` contains exactly the container PID from `crun state`.
During `run`, the PID 1 payload holds its first child alive, observes
`EAGAIN` on the next fork, then successfully forks again after the first
child exits. The guest verifies cgroup cleanup after both explicit deletion
and automatic retirement, alongside the existing isolation checks.

On 2 December 2026 the PID limit profile passed with the signed Alpine
`crun` 1.31 above, using AArch64 HVF and x86-64 TCG on QEMU 11.1.3.
The exact AArch64 runtime, probe and configuration also passed on Ubuntu
Linux `6.8.0-147-generic` with an ext4 root. Readback from both Vinix boot
images and the Linux disk verified the tested fixture bytes. Both Vinix
no-limit profiles passed, and the AArch64 rootless replay reproduced the
memory-file re-execution failure. All 14 hardware harness test files passed.

The 307 verified files under
`/Users/alex/.local/state/vinix/section17-crun-pids-20261202` include
the boot media, Linux control disk, signed APKs and verification logs,
guest serial transcripts and pinned source. The runner source base was
`2fd671bcdb76767f9607163575dcd3809682bc7c` with the recorded fixture
changes. The `SHA256SUMS` manifest has SHA-256
`b9add61cc16bccdf42111b5e6ac019704b7186cbae18158f5a75c5d642eff3c6`.
Other OCI resource controllers and runtime delegation remain separate
qualification gates.

## Cgroup v2 memory limit qualification

Set `VINIX_OCI_MEMORY=1` on the command above to use the rootful
[memory limit bundle](oci/memory-config.json). The fixture enables the memory
controller in the disposable guest's root cgroup and lets the standard
`cgroupfs` manager apply the OCI `linux.resources.memory.limit` of 64 MiB.
The probe reads its group's counters through a read-only cgroupfs bind mount.
[OCI memory specification](https://github.com/opencontainers/runtime-spec/blob/v1.1.0/config-linux.md#memory) · [Linux cgroup v2 memory interface](https://docs.kernel.org/admin-guide/cgroup-v2.html#memory-interface-files)

After `create`, the outer fixture verifies `memory.max=67108864` and checks
that `cgroup.procs` lists exactly the PID from `crun state`. During `run`,
PID 1 verifies that touching 8 MiB of anonymous memory raises
`memory.current` and that unmapping releases the charge. An inherited
cgroup member attempts to touch 128 MiB. PID 1 reaps it with `SIGKILL`,
observes increases in the `max`, `oom` and `oom_kill` counters, and finishes
the namespace and lifecycle checks. The outer fixture verifies group removal
after both explicit deletion and automatic retirement.

On 2 December 2026 this profile passed with the same signed Alpine
`crun` 1.31 on native AArch64 Vinix under HVF and x86-64 Vinix under TCG.
The identical AArch64 runtime, config and probe passed on Ubuntu Linux
`6.8.0-147-generic` from ext4.

| Guest | Before touch | After touch | After unmap |
| --- | ---: | ---: | ---: |
| Vinix AArch64 | 756,504 B | 9,196,056 B | 791,320 B |
| Vinix x86-64 | 9,670,040 B | 18,121,880 B | 9,712,792 B |
| Ubuntu Linux AArch64 | 876,544 B | 9,252,864 B | 851,968 B |

Media readback matched the pinned Vinix kernels, generated probe, init,
configuration and signed runtime. Both architectures passed fresh no-limit
and PID-limit replays. The existing AArch64 rootless re-execution failure
reproduced. All 14 hardware harness test files passed.

The evidence at
`/Users/alex/.local/state/vinix/section17-crun-memory-20261202/qualification`
retains the compressed boot media and control disk, transcripts, verified
input pins and fixture sources based on
`c5ef878ea844d994838fa4e3ed4af7d29d0f42d2`. All 41 files passed checksum
verification. The manifest SHA-256 is
`2968e29892e86f681acadfb698843275003d7e67782c23e9bf6d3cab4479d73e`.
The previous [PID limit evidence](#cgroup-v2-pid-limit-qualification)
retains the signed APKs, original kernels and firmware reused by the memory
tests.

## Cgroup v2 CPU quota qualification

Set `VINIX_OCI_CPU=1` on the command above to use the rootful
[CPU quota bundle](oci/cpu-config.json). The fixture enables the CPU
controller in the root cgroup. Crun's standard manager applies the OCI
`linux.resources.cpu` quota of 16,000 microseconds per 80,000-microsecond
period. After `create`, the outer fixture checks both fields of `cpu.max`
and matches the group's sole PID against `crun state`. [OCI CPU specification](https://github.com/opencontainers/runtime-spec/blob/v1.1.0/config-linux.md#cpu) · [Linux cgroup v2 CPU interface](https://docs.kernel.org/admin-guide/cgroup-v2.html#cpu-interface-files)

The PID 1 payload runs a single arithmetic loop for at least 750 ms and
reads `cpu.stat` before and after through a read-only mount. The test
requires recorded CPU use of at most half the elapsed time, at least three
periods and throttle events, and at least 100 ms of throttled time. It
also verifies group removal after both explicit deletion and automatic
retirement.

On 2 December 2026 the signed Alpine `crun` 1.31 profile passed on
Vinix AArch64 HVF and x86-64 TCG. The same AArch64 runtime, config and
probe passed on Ubuntu Linux `6.8.0-147-generic` from ext4.

| Guest | Elapsed | CPU use | Throttle events | Throttled time |
| --- | ---: | ---: | ---: | ---: |
| Vinix AArch64 | 796,625 µs | 172,866 µs | 10 | 613,890 µs |
| Vinix x86-64 | 781,562 µs | 175,144 µs | 10 | 603,148 µs |
| Ubuntu Linux AArch64 | 769,617 µs | 160,085 µs | 10 | 609,551 µs |

Boot-media readback verified the known Vinix kernels and the actual
config, init, probe and runtime in all three guests. Fresh no-limit,
PID-limit and memory-limit profiles passed on both Vinix architectures.
All 14 hardware harness test files passed.

The evidence at
`/Users/alex/.local/state/vinix/section17-crun-cpu-20261202` retains
the compressed boot images, Linux disk, transcripts, readback and source
inputs based on `4288f8ecdcefc3fe0a2853fe1a08841f87b716b7`. All 42 files
passed checksum verification. The manifest SHA-256 is
`3b31c82daff126b6a17acdceaec4f545e5ef8e277c25290184506c23d1a0a949`.
CPU weights, delegation and rootless execution remain open.

## Network and IPC namespace qualification

Set `VINIX_OCI_NAMESPACES=1` to exercise both namespaces in the standard
[rootful bundle](oci/config.json). The offline outer guest binds an abstract
Unix datagram socket and primes a named POSIX message queue. The container
must get `ECONNREFUSED` sending to the outer socket and `ENOENT` opening the
outer queue. Its PID 1 can then bind the same abstract name, create the same
queue name, exchange data using both, and unlink its queue. After crun
retires its state, the outer guest can still receive through its original
socket and verifies the exact single message in its original queue.
[Linux network namespaces](https://www.kernel.org/pub/linux/docs/man-pages/book/man-pages-6.13.pdf#page=3497) · [Linux IPC namespaces](https://www.kernel.org/pub/linux/docs/man-pages/book/man-pages-6.11.pdf#page=3417)

On 2 December 2026 this profile passed on AArch64 Vinix under HVF and
x86-64 Vinix under TCG using the signed Alpine `crun` 1.31 above. The
identical AArch64 runtime, config and probe passed on Ubuntu Linux
`6.8.0-147-generic` from ext4. One Linux control omitted the network
namespace and the outer socket accepted the datagram. The other omitted
the IPC namespace and the container could open the outer queue. Both
controls failed at their corresponding probe.

Readback from the two Vinix boot images and all three Linux disks
confirmed the pinned runtime, init, probe and intended config bytes.
The no-limit lifecycle passed on both Vinix architectures. The AArch64
CPU and x86-64 memory profiles passed their replays. All 14 hardware
harness test files passed.

The evidence at
`/Users/alex/.local/state/vinix/section17-crun-namespaces-20261202`
retains exact boot media, Linux control disks, transcripts and fixture
sources based on `bba172627e56acd25659eb67f3cf6e859d3ed68e`. All 48 files
passed checksum verification. The manifest SHA-256 is
`034fafc369e87a3fa05236ef49b4f5ddcc15d7ffcbc06b6f530464d05f0f5c57`.
The private IPv4/IPv6 stack and veth paths remain open.
