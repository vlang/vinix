# Native CMake and Ninja

The CMake profile configures a C project with the Ninja generator, builds it
and executes the exact resulting program. The direct Ninja profile builds and
executes the same thread and file project from a `build.ninja` file. The guest
controller runs both profiles in two fresh UID/GID 1000 workspaces. It verifies
the pinned tool and runtime inputs, the exact command sequences, matching
program hashes and each `42` readback. The guest runs without external networking.

## Reproduce on x86-64

Prepare an Alpine 3.21 x86-64 overlay from the packages in the retained
`packages.sha256` manifest. The SDK uses CMake `3.31.1-r0`, Ninja `1.12.1-r0`,
GCC `14.2.0-r4`, binutils `2.43.1-r3` and musl `1.2.5-r12`. The original
28 archives, package checksums and signature verification logs are retained
with the evidence. [Alpine package signature and data hashes](https://github.com/alpinelinux/apk-tools/blob/master/doc/apk-v2.5.scd)

Put `x86_64-linux-musl-gcc` and `x86_64-linux-musl-readelf` on `PATH`.
The first stage prepares the compiler, binutils, Ninja, BusyBox and musl
closure. It builds a static V `cc` launcher that adds the SDK's own system
header directory before invoking the relocated GCC. The second stage imports
CMake, its modules and its runtime dependencies. Each stage needs a fresh
destination. See the [development guest setup](README.md) for the fixture
compiler and sysroot.

```sh
v -cc cc run tools/development/stage-cmake-alpine.v \
  /path/to/alpine-overlay /path/to/new-compiler-prefix
v -cc cc run tools/development/stage-cmake.v x86_64 \
  /path/to/new-compiler-prefix /path/to/alpine-overlay /path/to/new-cmake-stage
v -gc none -cc cc run tools/development/stage.v x86_64 /path/to/new-development-tools

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK=/path/to/new-cmake-stage/sdk \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=cmake,ninja \
tests/development/run-guest x86_64 /path/to/kernel /path/to/new-development-tools /path/to/new-state
```

## 2 December 2026 x86-64 qualification

CMake 3.31.1 and Ninja 1.12.1 passed on Vinix x86-64 under QEMU TCG 11.1.3.
The controller verified 19 receipts. Both tools produced the same executable
and readback in each workspace. The executable SHA-256 was
`3b0cb4d9bd07b6e3fe465dd18c954a12d3e661025eb0e17d7784c8b49383f799`
and the `42` readback SHA-256 was
`73475cb40a568e8da8a045ced110137e159f890ac4da883b6b17dc651b3a8049`.

The guest used the Vinix release kernel from
`4c53fc9c383982d78a559a64872101225b9cdec4`, with SHA-256
`e74b2e9b8822074e3fe00f4c7b545bbed409d75abc96ffdecd5b27ef7854bdf2`.
`final-controller-tools.txt` and `final-controller-worktree.patch` identify
the controller source at `ffb9d85207392e8abafecd3fa4b423683893e567` and its
local fixture context. Staging under umasks `022` and `077` produced identical
SDK SHA-256 `dd32394ad3c19af9dd4acc47fd0dc41c8f43a7ca088fddd8af6796fccbb0a0f6`.
The copied runtime SHA-256 was
`421fe03f6542baa926141904bda7804513ff9bc37f428ed5882a8fe64e2084b6`.

Two controls reached the build systems and failed to find `stdio.h`. GCC
searched `/usr/include` after relocation with either the original driver
alias or an adjacent specs fragment. The passing SDK used the static `cc`
launcher and the original signed GCC executable.

The passing boot ISO, kernel, firmware, serial transcript, receipts, SDK
manifests, packages and both failed boot controls are retained under
`/Users/alex/.local/state/vinix/section17-cmake-x86-20261201`. The bundle
contains 82 files checked by `SHA256SUMS` with manifest SHA-256
`74bef3e283983282f5239de8de5ebb5726f45fb3d6e11e8c7825a7161aa03e0d`.
