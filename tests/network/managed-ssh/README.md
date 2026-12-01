# Managed OpenSSH listener

The guest exercises `vinix-admin services ssh-status`, `ssh-start` and
`ssh-stop` through the real authentication daemon and installed action files.
It uses the packaged OpenSSH executable on loopback, generates a disposable
host key, and checks the OpenSSH protocol identification. It checks idempotent
start and stop, missing keys, an occupied listen port, refusal of an ordinary
account through both entry points, and successful audit outcomes.

Run with a built Vinix kernel and a staged root containing the packaged PAM
OpenSSH server and its runtime libraries. The mode and toolchain variables
are shared with the hardware-platform tests.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/network/managed-ssh/run.v \
    aarch64 /path/to/kernel /path/to/staged-root /path/to/new-state
```

Use `x86_64` with its matching kernel and staged root.
[Hardware-platform test setup](../../hardware-platform/README.md)
