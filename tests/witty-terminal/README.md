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

## Hosted UI2 window title

For the title check, the ARM64 test ISO used the compositor built from Vinix
`53fc96e6c7f25f5e9bba1910517755c3d817eb9f` with the title changes in this
commit. Witty was rebuilt from `a5f12f2422fd1717dace27e33771b42545b42055`
with the same hosted backend. In QEMU, the Terminal shortcut opened a window
labelled Witty in the title bar and taskbar. The shell reported
`/usr/bin/witty` as its parent and `TERM=xterm-witty`.

The `client_frame`, `switcher`, and `i18n_apps` host suites passed. The title
checks cover legacy replies, truncated or invalid titles, and UTF-8 titles.
The [artifact directory](</Users/alex/.local/state/vinix/ui2-title.aFWqpM/artifacts>)
contains the test ISO, screenshot, serial log, and host test output.
`SHA256SUMS` has SHA-256
`14b36bda8709e27502ba91fd2ce338ef4c4079b6448e23272183647123c410b9`.

## Physical keyboard shortcuts

The ARM64 test image uses the Vinix 2026-11-28 release kernel and the live
initramfs from the hosted UI2 window-title check. The compositor was rebuilt
from Vinix `745e38a7f248e643cdd53dce2d93b832411346bd` with this change. The
ARM64 and amd64 Witty packages were rebuilt from
`a5f12f2422fd1717dace27e33771b42545b42055` with the Vinix keyboard patch.
Both passed static ELF inspection.

- On ARM64 QEMU with a VirtIO keyboard, Ctrl+Shift+T opened a tab,
  Ctrl+Page Up selected the previous tab, and Alt+2 selected the second tab.
  The two tabs showed distinct shell output.
- Ctrl+Shift+F opened search and matched text in the active pane. Escape
  dismissed it. Ctrl+C interrupted `sleep 20` and the shell accepted another
  command. Ctrl+Shift+W closed the selected tab after confirmation, and
  Ctrl+Shift+O created a split pane.
- The Witty decoder, framebuffer window, window shortcut, switcher, and client
  frame checks passed. The keyboard-layout suite hit the existing
  `missing Keyboard category` assertion on both the base and changed source.

The test ISO, binaries, QEMU screenshots and serial output, host test logs,
and checksums are saved together. [Artifacts](/Users/alex/.local/state/vinix/witty-keys.YfWniK)
