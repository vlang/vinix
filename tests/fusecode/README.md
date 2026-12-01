# FuseCode ISO smoke test

Run each command from the Vinix checkout against the corresponding built ISO.

```sh
./build-support/run-v-tool.sh "$PWD/tests/fusecode/boot.v" x86_64 /path/to/vinix-amd64.iso
./build-support/run-v-tool.sh "$PWD/tests/fusecode/boot.v" aarch64 /path/to/vinix-arm64.iso
```

The runner adds a test init to a disposable copy of the ISO. It starts the
packaged FuseCode in QEMU, fetches the browser page over loopback, redeems the
printed pairing link, checks that it cannot be reused, and sends a prompt to
a local provider fixture. The fixture checks the working directory and prompt
it received. The runner prints the artifact directory and reports success only
after the guest emits `FUSECODE_SMOKE_PASS`.

The tests use QEMU's bundled UEFI by default. Set `VINIX_AARCH64_FIRMWARE` or
`VINIX_OVMF_CODE` if your firmware is installed elsewhere.

Pass `--desktop` after an ISO path to start the compositor with
`--open=FuseCode` and check that the desktop launcher serves the browser page.

## 2026-12-01 result

The amd64 and arm64 desktop ISOs both passed the QEMU smoke test. Both archives
contained a static executable for their target architecture and the FuseCode
license. The imported FuseCode unit tests also passed on the build host.

The ISO builders used the kernel and desktop initramfs inputs from Vinix
`c34a6707e1d8d3a23d0b1bfe6e6dbb16290e4f75`, with FuseCode source from
`f4a70fba617d314480536473c07d03e75ecbfb3b`. The images, test overlays, logs and
input identities are in `~/.local/state/vinix/fusecode-iso.cIMnKE/`. The
`SHA256SUMS` file was verified and has SHA-256
`4c1e69d34dea81ef88a80a1c79d5a7010553f77f40699ec591c9660c265620fa`.

## Desktop launcher result

Start menu search, taskbar pinning, and package-terminal regression tests passed
on the build host. QEMU started the compositor from each test ISO and served
the FuseCode browser page through the desktop launcher. The amd64 emulator
timed out inflating the compressed boot archive, then passed with the same
archive extracted from its ISO and loaded uncompressed.

The rebuilt desktops used Vinix source snapshot
`ae138fe5f73cb9c59553f86136061d6ed9f4a1d5` with kernels and base desktop userlands
from `c34a6707e1d8d3a23d0b1bfe6e6dbb16290e4f75`. The test images, receipts,
and logs are in `~/.local/state/vinix/fusecode-desktop.7nT0kR/`. The verified
`SHA256SUMS` file has SHA-256
`ba58091d5238a351858d0a3650b561c0854af48d22b97bbd7a9212bb4489b073`.
