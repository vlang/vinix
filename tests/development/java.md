# Native OpenJDK reference project

The [Java SDK stager](../../tools/development/stage-java.v) imports a complete
native JDK with its musl library closure. Prepare the overlay from signed
packages for the selected architecture. The Alpine layout puts OpenJDK 25 in
`usr/lib/jvm/java-25-openjdk`. Raw APK extraction skips maintainer scripts. Run
[`build-support/java-cacerts`](../../build-support/java-cacerts) with the
overlay's `usr/share/ca-certificates/mozilla` input and
`etc/ssl/certs/java/cacerts` output to materialize the trust store.

On an x86-64 kernel, use the existing ordinary-account reference gate.
`KERNEL_DIR` must contain `bin/vinix`, and `TOOLS` must be a matching
[staged development toolkit](../../tools/development/README.md).

```sh
v -cc cc run tools/development/stage-java.v \
  x86_64 "$OVERLAY" java-25-openjdk "$STAGE"

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK="$STAGE/sdk" \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=java \
VINIX_DEVELOPMENT_REFERENCE_JIT=1 \
tests/development/run-guest x86_64 "$KERNEL_DIR" "$TOOLS" "$STATE"
```

Use fresh output directories. The disposable fixture administrator grants
`wxallowed` to the pinned JDK bind mount with `ro,nosuid,nodev` and checks
that UID/GID 1000 cannot remount or modify it. A JIT-enabled request must be
denied before approval, outside that mount and after revocation. Each private
workspace records the pinned tools and actual JIT requests while compiling a
thread and file project, packaging an executable JAR with fixed timestamps,
and running it. The controller checks both receipts for matching class, JAR
and `42` readback hashes. The earlier [ARM64 Java check](README.md) used the
same gate with OpenJDK 25.0.4.

## 2 December 2026 x86-64 qualification

OpenJDK, `javac` and `jar` 25.0.5.1 passed in two fresh UID/GID 1000
workspaces under QEMU 11.1.3 TCG. The controller verified 19 native receipts,
including the three version commands and the compile, package and run
commands for each workspace. The guest passed JIT approval and revocation
checks and ran with networking disabled. The artifacts matched across the
two workspaces.

| Artifact | SHA-256 |
| --- | --- |
| `Project.class` | `d62742a5498c2bee7586977ca7d6edfa5b95726b826f4aaa50fcc34dec0be133` |
| `project.jar` | `2c6069e39825af9eaad89fb89ec77c7fb0db90e13cbe8ee4c0dd0aa73bfdaf69` |
| `project.data` containing `42` | `73475cb40a568e8da8a045ced110137e159f890ac4da883b6b17dc651b3a8049` |

The SDK came from 33 Alpine 3.24 APKs with verified RSA signatures and
signed payload hashes. The corrected stager in `d7271648a` kept its output
directory private and generated identical SDK trees under umasks `022` and
`077`. The SDK SHA-256 was
`65dab2c0fef6c89c8b32d38ff4480c2f02c7a7d59d9669849a9da37ef6f58c3c`,
matching the guest input. The imported JDK tree SHA-256 was
`e03f76591f7c4a3e726e5a66b1aeef578e3bcd776be003b68fbacfaa0d42a6c5`,
and the guest runtime tree SHA-256 was
`e71252e1cf5014e19a550fefc1f3c1a28c9d1cdbbb11a73c559d0f978342a502`.
All four host reference and qualifier test files passed.

The controller source was `099653b6a977cce6d889dfaae0ff87e32f20bb9b` with
the recorded fixture context. The boot used the same pinned release kernel
as the [x86-64 CMake and Ninja gate](cmake.md#2-december-2026-x86-64-qualification),
from `4c53fc9c383982d78a559a64872101225b9cdec4`, with SHA-256
`e74b2e9b8822074e3fe00f4c7b545bbed409d75abc96ffdecd5b27ef7854bdf2`.
The tested ISO SHA-256 was
`bc86b1962c6e5524700dd2acf5149f024e5c07091972dda42562c3cc4ca5c299`.
Independent extraction verified the kernel, fixture init, Java tools and
musl binaries in that ISO against the recorded input pins.

The 76-file evidence bundle is retained under
`/Users/alex/.local/state/vinix/section17-java-x86-20261202`. It includes
the signed APKs and indexes, staging manifests, exact boot ISO in Zstandard
format, firmware, staged development toolkit, controller receipts and serial
transcript. `SHA256SUMS` passed in full with manifest SHA-256
`c8c7e8541f43c663486f5926e72041477cc42348ab4fcd742085ec114c27d542`.
Decoding `guest/test.iso.zst` reproduced the tested ISO digest.
