# Native HTTPS

Vinix runs the signed Alpine OpenSSL executable as UID/GID 1000 in a network-isolated
guest. In two private workspaces, the fixture creates a new P-256 certificate
authority and a signed server certificate with DNS SAN `https.vinix.test`.
The server binds an unprivileged port on `127.0.0.1`. The client checks the
configured trust root, the hostname and the negotiated TLS version. It compares
the complete HTTP 200 response and the JSON body `{"answer":42}` with the
expected bytes over both TLS 1.2 and TLS 1.3.

Two TLS 1.3 controls require certificate verification failure and no HTTP
response. One uses a separately generated trust root and the other keeps the
trusted root and changes the expected hostname. Each workspace requires mode
0600 on its account-owned keys, stores the keys outside the document root,
reaps the server after retiring its owned process group, and deletes the keys
with the rest of the workspace. The boot media and retained output contain
only the input programs, result markers and public diagnostics.
[OpenSSL client](https://docs.openssl.org/3.3/man1/openssl-s_client/) · [OpenSSL server](https://docs.openssl.org/3.3/man1/openssl-s_server/)

## Reproduce

Supply a Vinix kernel and the four retained Alpine 3.21 packages for
`aarch64` or `x86_64`. The runner checks the architecture-specific SHA-256
pins of OpenSSL, libssl and libcrypto `3.3.7-r2` and musl `1.2.5-r12`
before extracting the runtime files. The controller uses the native
guest harness, requires QEMU and `bsdtar`, and accepts the same
[compiler and firmware setup](../hardware-platform/README.md#what-a-run-needs).

```sh
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|tests/hardware-platform' \
  run tests/development/tls/run.v aarch64 /path/to/kernel \
  /path/to/signed-alpine-apks /path/to/new-state
```

Choose `x86_64` for the x86-64 guest. For AArch64, set
`VINIX_AARCH64_SYSROOT` when the native harness cannot find the musl sysroot.
The state directory contains the package and native ELF hashes and the
guest boot command and serial verdicts.

## 2 December 2026 qualification

ARM64 HVF and x86-64 TCG both passed two workspaces under QEMU 11.1.3.
Each verified the exact response over TLS 1.2 and 1.3 and logged rejection
of the independent trust and hostname controls. The x86-64 control without
explicit COM1 routing timed out after initramfs unpacking without fixture
output. The passing x86-64 guest directs fixture output to COM1 and uses
2 GiB RAM and a 300-second outer deadline.

All eight signed APK control records and payload hashes verified against
the Alpine architecture keys. Supplying x86-64 packages to the ARM64 runner
failed the pinned digest check before boot. Independent readback matched both
embedded kernels and the fixture inputs. The x86-64 ISO also carries the
builder's `/.vinix-image-id`. Both final QEMU commands used `-nic none`.
[Alpine APK signature format](https://github.com/alpinelinux/apk-tools/blob/master/doc/apk-v2.5.scd)

The kernels came from the [page-fault qualification](../perf-task-clock/README.md#page-fault-qualification).
The audit records the TLS controller base `7309bd5569b8391a61a811297ff0a677a9feab73`
and the exact source patch. The scope includes the original packages, signatures,
boot images, firmware, readback and serial transcripts.

| Input SHA-256 | ARM64 | x86-64 |
| --- | --- | --- |
| Kernel | `24813eacd77d42a99767ded8c014cf2a2b22d82a02bc31d585f70f98d45cd8e2` | `10ffd637e7747b982c0b86625e40c3fd24ce333793640610b6336e09e61cb92a` |
| Native OpenSSL | `6c66519479e9da531f03565a16fe92f4ee65099926d3c3846e3311d724aa14b3` | `2d98bb21bce159e6b775fc7a1c1f362bf30a425301d57ef131281fc3d7f7202f` |

The retained bundle at
`/Users/alex/.local/state/vinix/section17-native-tls-20261202` passed all
169 checksums in a separate verification after the inventory tool ran outside
the bundle. Its `SHA256SUMS` digest is
`70ddaf219a80e38a753843fdcb8a0ca5164a4499293986432603d4e912e0a12f`.
