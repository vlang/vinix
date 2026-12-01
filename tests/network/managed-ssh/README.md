# Managed OpenSSH listener

The guest exercises `vinix-admin services ssh-status`, `ssh-start` and
`ssh-stop` through the real authentication daemon and installed action files.
It uses the packaged OpenSSH executable on loopback, generates a disposable
host key, and checks the OpenSSH protocol identification. It checks idempotent
start and stop, missing keys, an occupied listen port, refusal of an ordinary
account through both entry points, and successful audit outcomes.

The fixture also stages the system diagnostics CLI. It checks exactly one
record per listener transition, including an unexpected SIGKILL and a
stopped listener that forces a bounded shutdown to escalate. It verifies
raw wait status and listener PID in the system journal, ordinary-account
denial, and redaction of identifiers in the exported counts.

Run with a built Vinix kernel and a staged root containing the packaged PAM
OpenSSH server and its runtime libraries. The mode and toolchain variables
are shared with the hardware-platform tests.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/network/managed-ssh/run.v \
    aarch64 /path/to/kernel /path/to/staged-root /path/to/new-state
```

Use `x86_64` with its matching kernel and staged root.
[Hardware-platform test setup](../../hardware-platform/README.md)

## Retained results

Revision `a507df969` passed on AArch64 HVF and x86-64 TCG. The retained
workspaces contain the staged OpenSSH runtime, compiled account tools and
fixture, kernel digests, and serial and QMP logs. Each has a verified adjacent
`.inventory.json` under `~/.local/state/vinix`.

| Architecture | Workspace | Inventory SHA-256 |
| --- | --- | --- |
| AArch64 | `section18-managed-ssh-arm64-qualified` | `4653a4158d19c37cc9bf371dd467c3f539044de76ac1dc03f36736f50e4c52cc` |
| x86-64 | `section18-managed-ssh-amd64-qualified` | `1dc86be9ec4fb3f2ea6cbe43479d2968f7720eebba1a4776a8699895aed11301` |

### System journal qualification

Revision `43c2989e1` passed on AArch64 HVF and x86-64 TCG, including the
unexpected listener exit, forced shutdown, authorization boundaries, and
aggregate counters. The five native journal checks also passed with heap
tracking, including repeated writes, privacy, and rotation.

The complete fixture workspaces and host test log are retained in
`~/.local/state/vinix/section18-managed-ssh-journal/managed-ssh-journal.tar.gz`.
The archive matched every file, path, type, mode, and link in the test
workspace. Its SHA-256 is
`ce1f21022f0c031304ceb517ca15fadab7567658708e39897d3d371f199d159c`.
