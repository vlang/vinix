# Live Activity Monitor installation

Run the fixture with an AArch64 Vinix kernel, a production desktop initramfs,
and a published Activity Monitor binary and its version marker.

```sh
v -cc clang -enable-globals \
  -path '@vlib|@vmodules|.|tools|tools/packages|desktop/tools|tests/linuxkpi|tests/hardware-platform|build-support' \
  run tests/activity-monitor/live-sync/run.v KERNEL DESKTOP_INITRAMFS \
  PUBLISHED_ACTIVITY VERSION /path/to/new-state
```

The controller uses the hardware fixture's AArch64 compiler and QEMU setup.
Use a short state path for the QMP socket. The controller boots a private
copy of the image with its production init and packaged desktop. It stages
`vinix-files-sync` from the checkout and replaces the optional release-check
helper with a guest observer. The guest receives an ephemeral QEMU user
network and an isolated host package server.

The observer waits for graphics mode, verifies the packaged Activity Monitor
bytes, and reports that there is no live version marker. Only then does the
host publish the new binary and version. The guest checks the installed
executable's SHA-256, mode and ownership, the version marker, and the
packaged desktop's hash. The controller requires guest-initiated shutdown
and refuses a reported compositor restart.
