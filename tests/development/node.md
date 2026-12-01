# Native JavaScript, TypeScript and npm

The development reference gate runs three projects as UID/GID 1000 in two
fresh workspaces in a Vinix guest. Node writes and reads a file and checks
SHA-256 support. TypeScript compiles a strict ES2020 project and Node executes
the emitted JavaScript. npm packs a local package, installs its archive offline,
and Node resolves the installed package. The dependency's `postinstall` would
fail if it ran. All three projects must produce a `42` readback file.

Prepare a musl Node.js prefix with `bin/node`, `lib/node_modules/npm` and
`lib/node_modules/typescript`. The runtime overlay contains the matching musl
loader in `lib` and any needed ELF libraries in `lib` or `usr/lib`. Use the
architecture-specific `readelf` from the Linux/musl cross-toolchain. Supply a
fresh staging directory.

```sh
v -cc cc run tools/development/stage-node.v \
  aarch64 /path/to/node-prefix /path/to/runtime-overlay /path/to/new-node-stage

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK=/path/to/new-node-stage/sdk \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=node,typescript,npm \
tests/development/run-guest aarch64 /path/to/kernel /path/to/staged-tools /path/to/new-state
```

Use `x86_64` in both commands for that architecture. If the host's AArch64
musl SDK is outside the default checkout location, set `VINIX_AARCH64_SYSROOT`
and the matching `CC` for fixture compilation. See the
[development guest setup](README.md).

The stager imports runtime library dependencies recursively and records the
source package trees, ELF input hashes and final SDK tree hash in
`reference-sdk.json`. It copies contained package data and relative links
directly, with Python helpers excluded. The `bin/tsc` and `bin/npm` entries
resolve to the JavaScript CLIs in the copied packages.

Vinix runs the tools and workloads with `node --jitless`, using its default
memory policy. The controller verifies all three version commands, exact
project argv and executable hashes, the typed source and emitted JavaScript,
and the package archive, lock file and installed source. Two workspaces must
produce matching artifacts. This gate covers interpreted Node workflows and
offline npm packaging. Runtime code generation, WebAssembly, native npm
addons, network registries and graphical IDE workflows require their own
qualification. [Node.js command-line documentation](https://nodejs.org/api/cli.html#--jitless)

## 1 December 2026 qualification

The input prefix used the Node.js project's v24.22.3 musl binaries, bundled
npm 11.19.1 and TypeScript 5.9.3. The staging run verified the Node archive
SHA-256s and the TypeScript archive's registry SHA-512. The ELF libraries
came from the prepared Alpine 3.21 developer runtimes. [Node.js musl archives](https://unofficial-builds.nodejs.org/download/release/v24.22.3/), [TypeScript package](https://www.npmjs.com/package/typescript/v/5.9.3)

Both guests used QEMU 11.1.3 and kernels from Vinix release source revision
`4c53fc9c383982d78a559a64872101225b9cdec4`. V `675daad` built the fixtures and
static development tools. The passing gates each validated 19 native receipts.

| Guest | Passed in both workspaces |
| --- | --- |
| AArch64 HVF | Node file/crypto project and TypeScript compile/run/readback |
| x86_64 TCG | Node file/crypto project, TypeScript compile/run/readback and npm offline pack/install/resolve |

The AArch64 three-profile run passed both compiler projects and packed the
npm archive, then `npm install` exited on `SIGABRT`. That run stays failing.
The host ran all three profiles successfully. The complete pass and failure
receipts, serial transcripts, fixture/ISO inputs and SDK pins are retained in
`~/.local/state/vinix/section17-node-20261201/reference-gate.tar` with
`reference-gate.tar.sha256` beside it.

### AArch64 npm regression

The original kernel's `cpu-power` fixture read `<unknown>` from
`scaling_cur_freq` on a CPU without a frequency source. The abort's saved
return address `0x19a924c` places the call at `0x19a9248` inside libuv's
`uv_cpu_info`. That function scans `scaling_cur_freq` as an unsigned integer
when the attribute opens. Linux omits the policy attribute when it has no
driver and emits a decimal rate for a published attribute. The Vinix fallback
now omits `scaling_cur_freq` when neither a current-rate provider nor a fixed
nominal rate is available. A published attribute emits a decimal rate and can
report zero while a driver has no measurement. [libuv CPU enumeration](https://github.com/nodejs/node/blob/v24.22.3/deps/uv/src/unix/linux.c#L1640-L1811), [Linux CPU frequency sysfs](https://github.com/torvalds/linux/blob/v6.12/drivers/cpufreq/cpufreq.c#L687-L699), [Linux CPU policy registration](https://github.com/torvalds/linux/blob/v6.12/drivers/cpufreq/cpufreq.c#L1273-L1351)

The isolated AArch64 and x86_64 production builds used source revision
`d4b381a890d1b6ed9637c2084ce97bfecb944131` with the CPU frequency change.
Default and simulated `cpu-power` passed on both architectures. The AArch64
HVF guest then passed all three Node, TypeScript and offline npm workflows
in both UID/GID-1000 workspaces using the original SDK and qualifier, with 19
validated native receipts. The corrected run used a single active CPU. The
kernel build logs, baseline and corrected CPU fixtures, exact native gate and
their inputs are in
`~/.local/state/vinix/section17-node-20261201/cpu-frequency-fix.tar` with the
SHA-256 checksum beside it.
