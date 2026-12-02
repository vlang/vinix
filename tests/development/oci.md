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
for the probe. `OCI_AARCH64_CC` selects another compatible cross-compiler.
The kernel setup follows the [hardware test prerequisites](../hardware-platform/README.md).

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
creating a file under the container root. IPC and network namespace behavior
still need independent probes. [crun options](https://github.com/containers/crun/blob/1.31/crun.1.md)

On both kernels, `create` returned success, `state` reported `created`, and
explicit `delete --force` removed the created state directory. `run` executed
the probe to completion and retired its own state. A subsequent `state` query
failed and the path was absent. Resource limits, rootless execution, additional
security policy and orchestration remain separate qualification gates.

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
