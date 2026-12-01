# Native Rust and Cargo

The Rust profile compiles a threaded project and checks the file it writes.
The Cargo profile resolves a local path dependency and generates a lockfile,
then builds and tests with Cargo in locked, offline mode. It executes the
application and checks its file readback. Each project must write `42`.
The native controller runs both profiles in two fresh UID/GID-1000 workspaces.
It verifies the exact command order, executable and tool hashes, lockfile
and matching project artifacts. [Cargo build options](https://doc.rust-lang.org/stable/cargo/commands/cargo-build.html)

## Reproduce

Prepare one Alpine overlay with the matching Rust, Cargo, GCC, binutils,
musl-dev and runtime packages. The stager selects `rustc`, Cargo, the GCC
link driver, GNU ld, the Rust standard library, and the static musl and GCC
objects needed for linking. It omits GCC's C/C++ compiler backends. `rustc`
uses the staged GCC driver and a pinned sysroot for both profiles.

Place the matching musl cross-toolchain `readelf` on `PATH` and run the
stager with a fresh destination. It checks the ELF architecture and loader,
imports the ELF dependency closure and records input and output hashes in
`reference-sdk.json`. The compiler's two largest libraries remain beside its
relocated sysroot to avoid a second copy in the guest runtime directory.
The stager requires the compiler and Cargo to use the same overlay.
Stage the development commands from the same Vinix checkout so the guest
qualifier uses the SDK's pinned linker.

```sh
v -cc cc run tools/development/stage-rust.v aarch64 \
  /path/to/alpine-overlay /path/to/new-rust-stage
v -gc none -cc cc run tools/development/stage.v aarch64 /path/to/new-development-tools

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK=/path/to/new-rust-stage/sdk \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=rust,cargo \
tests/development/run-guest aarch64 /path/to/kernel /path/to/new-development-tools /path/to/new-state
```

Use `x86_64` in all three commands for the amd64 SDK and guest. See the
[development guest setup](README.md) for the fixture compiler and sysroot.
The gate uses a disposable Vinix guest with no external network interface.

## 1 December 2026 AArch64 qualification

Both profiles passed twice as UID/GID 1000 on AArch64 HVF with QEMU 11.1.3.
The controller verified 19 receipts and matching hashes for the Rust and Cargo
executables, the Cargo lockfile and both readback files. The guest booted Vinix
revision `2d8498bed484a49c0c51db36a5b56cbceb31c758`, kernel SHA-256
`11f43c9d5b68a5f0a85076d40484e15d8056690c1f86ce09fe6a3c731ea6a735`.

The SDK used the Alpine 3.21 AArch64 Rust and Cargo `1.83.0-r1` packages,
GCC `14.2.0-r4`, binutils `2.43.1-r3` and musl `1.2.5-r12`. Its tree hash was
`daabded6c34fe027192bc886ed05c2a710463a455024847380f2d413af91f9c0`.
The first control reached the real Rust and Cargo binaries and reported that
Alpine's target did not support Rust's `link-self-contained` option. The
passing builds used the pinned GCC and musl link closure above.
[Alpine Rust package](https://pkgs.alpinelinux.org/package/v3.21/main/aarch64/rust)

The complete passing boot image and receipts, failed linker-option control,
exact package archives, SDK staging manifests and checksums are retained at
`/Users/alex/.local/state/vinix/section17-rust-20261201`.
`guest-link` contains the complete passing boot image. A repeat with the
final qualifier passed both workspaces and independently verified 19
receipts. `guest-repeat` contains that run's receipt, serial transcript,
fixture and ISO SHA-256. The repeat used a private RAM volume for the image
after shared disk space ran out during ISO assembly.

## 1 December 2026 x86-64 qualification

Both profiles passed in two fresh UID/GID 1000 workspaces on x86-64 TCG with
QEMU 11.1.3 and networking disabled. The controller verified 19 receipts and
matching Rust and Cargo executables, Cargo lockfiles and readback hashes.
The guest used the Vinix release kernel from
`4c53fc9c383982d78a559a64872101225b9cdec4`, with SHA-256
`e74b2e9b8822074e3fe00f4c7b545bbed409d75abc96ffdecd5b27ef7854bdf2`.

The SDK used Alpine 3.21 x86-64 Rust and Cargo `1.83.0-r1`, GCC `14.2.0-r4`,
binutils `2.43.1-r3` and musl `1.2.5-r12`. The SDK tree SHA-256 was
`c550c3c45c093ac6105dfe097291e4801c094acc0dbdb7763f9ef51092f2b9f1`.
The first run used a qualifier built before the pinned linker support. Both
tool version checks passed, and both builds asked for `cc`. The passing run
restaged the development tools from the current checkout.
[Alpine x86-64 Rust package](https://pkgs.alpinelinux.org/package/v3.21/main/x86_64/rust)

The receipts, serial transcripts, tool binaries, completed boot ISO, and
32 original Alpine package archives are preserved at
`/Users/alex/.local/state/vinix/section17-rust-x86-20261201`. `versions.txt`
and `build-worktree.patch` identify the tool source and local build context.
The original receipt manifest `SHA256SUMS` retains its SHA-256
`32df47c10dac8d4b2ed2f9d60bce8719719897990e76c79ec406dc678e564108`.
`complete-inputs.sha256` binds that manifest to the boot ISO and package archives.
Its SHA-256 is `8ad5921ea52dc2636ae0ad74a4050375ccd68633e002cc54f6216134a28561ce`.

Broader Cargo registry, procedural macro, build-script and C FFI workflows
remain open on both architectures.
