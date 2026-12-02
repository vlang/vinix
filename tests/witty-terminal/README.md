# Witty terminal image check

The ARM64 test ISO uses the Vinix 2026-11-28 live image with the rebuilt
compositor, Witty executable, and its resources. The compositor was built from
Vinix `2d19db05cf114e218955e8bdd8099319ddb0cfe4` with the Terminal launcher change
in this commit. Both architecture packages were built from Witty
`a5f12f2422fd1717dace27e33771b42545b42055` with the Alpine musl SDKs.

- Both ELF inspections show the expected architecture and static linkage. Both
  cached staging runs produced byte-identical executables. ARM64 staging
  rejects the amd64 executable.
- The ARM64 ISO reached the desktop in QEMU with HVF. The Terminal shortcut
  opened `/usr/bin/witty` with `TERM=xterm-witty`. The shell reported
  `Vinix aarch64`. Resizing changed the PTY from 19×66 to 24×75. Ctrl-C
  interrupted `sleep 20`, and the shell accepted the next command.
- The rebuilt compact archive passed `scripts/deploy-m1-efi.sh
  --check-desktop-initramfs`. The original archive was rejected for missing
  `/usr/bin/witty`. This check covers the deployment payload.

The [artifact directory](</Users/alex/.local/state/vinix/witty-terminal.kSDByl/artifacts>)
contains the test ISO, QEMU screenshot and serial log, compact archive, and
inspection results. `SHA256SUMS` has SHA-256
`e27d75c6c6e5d65d48216b9a20130a87e32b192a872f1be451dd01fb4c9fad54`.
