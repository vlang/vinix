# Native C and C++ on x86-64

The development guest runs the C and C++ profiles as UID/GID 1000 using a
prepared native musl SDK under `/opt/native`. Both projects compile with
symbols, create and join a thread, and write and read back `42`. The C++17
project also uses the standard library's vector and file streams. The
controller independently verifies the Vinix kernel and ordinary account,
the pinned compiler and runner executables, the compile and execution
statuses, and the exact artifact path executed by each profile.

## Reproduce

Use the Alpine 3.21 x86-64 package archives pinned by the
[native CMake and Ninja report](cmake.md), plus `g++-14.2.0-r4.apk` and
`libstdc++-dev-14.2.0-r4.apk`. Extract the verified package payloads into one
overlay. The additional packages provide the native `g++` driver, its
`cc1plus` backend, and the matching C++ headers and link libraries.
[Alpine g++](https://pkgs.alpinelinux.org/package/v3.21/main/x86_64/g%2B%2B), [Alpine libstdc++ development package](https://pkgs.alpinelinux.org/package/v3.21/main/x86_64/libstdc%2B%2B-dev)

Put `x86_64-linux-musl-gcc` on `PATH`. The native SDK stager builds `cc`
and `c++` launchers that invoke the original signed-package GCC drivers
with SDK-relative system header paths. The `c++` launcher searches the
libstdc++ headers before musl so `#include_next` reaches the C headers.
Each command uses a fresh destination.

```sh
v -gc none -cc cc run tools/development/stage-cmake-alpine.v \
  /path/to/alpine-overlay /path/to/new-compiler-prefix --cxx
v -gc none -cc cc run tools/development/stage.v x86_64 /path/to/new-development-tools

VFLAGS=-enable-globals \
tests/development/run-guest x86_64 /path/to/kernel /path/to/new-development-tools \
  /path/to/new-state /path/to/new-compiler-prefix
```

The [development guest instructions](README.md) describe the fixture
compiler and SDK import. The controller copies and pins the SDK and the
guest loader's runtime libraries. The guest uses QEMU without networking.

## 2 December 2026 qualification

GCC and G++ 14.2.0 built and ran both projects on Vinix x86-64 under QEMU
TCG 11.1.3. The controller verified 15 receipts and recorded both executables.

| Executed project | SHA-256 |
| --- | --- |
| C | `54038cea349bc5331c678ea00b3c9ad8514c7ac5a7c427ccd959ce7cd6cf5343` |
| C++17 | `a660891438239b9d2452bb410ea7879a7a340f4adeacb728c47e925eda208fdb` |

The Vinix release kernel came from `4c53fc9c383982d78a559a64872101225b9cdec4`
and had SHA-256 `e74b2e9b8822074e3fe00f4c7b545bbed409d75abc96ffdecd5b27ef7854bdf2`.
The controller source was `9c0e086ac56106267adc7ca317144d5a7fbd251c` with the
local fixture context recorded in `controller-worktree.patch`. The compiler
SDK and runtime import SHA-256 was
`f4f0b7ef8a9ec847521df20e2e30af3906ea3713dec4c296dc5e7d01913794ae`.
The first image assembly reached the scratch volume limit before boot.
The passing retry used the same kernel, tools and compiler SDK in fresh state.

The boot ISO, receipts, serial log, stager source pins, and both additional
signed Alpine packages are retained under
`/Users/alex/.local/state/vinix/section17-c-cpp-x86-20261202`. The 21-file
`SHA256SUMS` manifest has SHA-256
`be6d11d3b5c836e8a4907890b94d89ef5b0c17870fe1c00348f5ebd4c9dafddd`.
`shared-inputs.sha256` pins the kernel, firmware, development tools archive
and complete Alpine input manifest in the CMake and Ninja evidence bundle.
