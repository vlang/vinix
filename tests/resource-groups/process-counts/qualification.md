# Live cgroup process count qualification

Both production kernels built from `b60be6ac9eef922fe0551a06faa440b3850dd367`
with the cgroup change in `ea15807f0600b18faf7b0cf466c1fd6777ad2fb3`.
AArch64 HVF and x86_64 TCG passed the [guest checks](README.md) and powered off
afterward. The two host controller suites passed. The allocation scan found
the same 385 normalized sites and 161 inherited allowance failures before and
after the change.

The complete archive is on the mounted RAM volume at
`/Volumes/V18Cgroup/cgroup-process-counts.ordered.tar.xz` with SHA-256
`4d1679864c44b2406ecd1e471f4cd89c376bdd1195c0c406a4c7da017abf1701`.
The archive checker matched the complete typed inventory, including kernels,
probe ELFs, boot media and guest logs. Data volume writes hit `ENOSPC` during
the full copy. The durable receipts contain the serial logs, QEMU arguments,
source pins, allocation results and full bundle manifest at
`~/.local/state/vinix/section18-cgroup-process-counts/audit-receipts.tar.gz`
with SHA-256 `b029f3966b202d7f1afb6085e6a8ef1939e1057d604d925c8b3067bf5545804a`.
