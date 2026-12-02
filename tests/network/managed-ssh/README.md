# Managed OpenSSH listener

The guest exercises `vinix-admin services ssh-status`, `ssh-status-json`,
`ssh-check`, `ssh-start`, `ssh-stop`, and `ssh-reload` through the real
authentication daemon and installed action files. It uses the packaged
OpenSSH client and PAM server on loopback, generates
disposable host and client keys, and checks the OpenSSH protocol identification.
It checks idempotent start and stop, missing keys, an occupied listen port,
refusal of an ordinary account through both entry points, and audit outcomes.
For the occupied port, the fixture delays execution of packaged `sshd` beyond
the previous startup grace period and sends a readiness packet from another
root PID. The real listener reports its exit and the service removes both
control sockets. Successful startup and reload are checked on IPv4 and IPv6.
The supervisor accepts OpenSSH's Unix datagram readiness notification only
from the child it launched. OpenSSH sends it after opening its listeners.
[OpenSSH listener startup](https://github.com/openssh/openssh-portable/blob/V_9_9_P2/sshd.c#L1624-L1636)

Reload refuses a stopped listener and invalid configuration, and bounds a
blocked host key read. The valid reload moves the listener to a new port under
the same PID. One authenticated session exchanges data before and after that
change.

The standalone check runs with the managed listener stopped and during an
authenticated session. The fixture verifies fixed diagnostics for a missing
key, an invalid directive and a blocked host key, as well as the caller's
authorization and audit outcomes. It compares the listener PID, active port,
session state and saved profile around the validation command.

The guest then saves the SSH profile on an ext2 `/root` volume and reboots
with a fresh RAM root. It checks boot startup, the saved password setting,
and a login pinned to the original host key. It also checks that a repeated
startup request in the same boot respects `ssh-stop` and that `ssh-disable`
removes the saved profile. Creating the test disk requires `mke2fs`.

The JSON status checks cover the listener and saved profile independently
before and after reload, stop, startup on the next boot, and profile removal.
They check exact output locally and over the pinned SSH login after reboot,
refusal of an unsafe profile and ordinary-account denial through both entry
points.

The fixture also stages the system diagnostics CLI. It checks exactly one
record per listener transition, including an unexpected SIGKILL and a
stopped listener that forces a bounded shutdown to escalate. It verifies raw
wait status, validation refusal, and signal delivery with the listener PID in
the system journal. It also verifies ordinary-account denial and redaction of
identifiers in the exported counts.

Each authorized `ssh-check` writes one `service_check_passed` or
`service_check_failed` record under the `sshd` component. The fixture checks
the outcome sequence and exported counts. It checks the stored rows for zero
PID and value and confines the payload to the journal schema. Denied checks
and internal validation during startup or reload add no standalone check
records.

Run with a built Vinix kernel and a staged root containing the packaged OpenSSH
client, PAM server and the PAM runtime modules shipped with Vinix. The mode and
toolchain variables are shared with the hardware-platform tests.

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

### Configuration reload qualification

Implementation `1a612848b` passed on AArch64 HVF and x86-64 TCG with the
packaged OpenSSH 9.9p2 client and PAM server, using the retained kernels from
`c69c7fb04`. All five native account authorization, administrator CLI, and
diagnostics journal test files passed.

The checked archive is
`~/.local/state/vinix/section18-ssh-reload.xWvx3l/managed-ssh-reload.tar.gz`.
It retains both guest workspaces, the V fixture sources, the native test log,
and the input checksums. The archive matched all bytes, paths, types, modes,
and link targets in the retained workspace. Its SHA-256 is
`7546450770890f960d7901af2e6e04fbf05333911d501f41ba917f24b8df1475`.

### Boot persistence qualification

The account tools built from `9606cb8e0` with the SSH persistence changes
passed the two-boot test on AArch64 HVF and x86-64 TCG. The second boot
accepted a fresh connection pinned to the first boot's host key and retained
the configured port and password-authentication setting. The administrator
CLI and authorization test suite also passed.

The fixture workspaces and kernel-independent tool builds are retained under
`~/.local/state/vinix/m1-ssh-persist.rYCXvS`. The `SHA256SUMS` digest is
`1417f20fa93717b32ed03e2e0ecf8d5c100110bec004ac9e461746aaa7002192`.

### Configuration preflight qualification

Implementation `12cfefa51` passed the two-boot managed SSH suite on AArch64
HVF and x86-64 TCG using packaged OpenSSH 9.9p2 and kernels from `14021c7db`.
The guest verified administrator authorization and its audit entries, fixed
failure diagnostics, the timeout on a blocked host key, and that validation
left the running listener, authenticated session, and saved profile intact.
All four native administrator CLI and authorization test files passed.

The two restored workspaces matched their archives under
`~/.local/state/vinix/section18-ssh-preflight.j5J1Z0/proof`. The bundle includes
the native and guest logs, test commands, tool versions, and input checksums.
The adjacent `proof.inventory.json` verified the retained bundle and has SHA-256
`cc546aad8654bcd9118ba58802e5d76d7c444ffd1b2ce0187e5f697c6cedee83`.

### Configuration preflight journal qualification

Implementation `36e09ea5d` passed the two-boot managed SSH fixture on AArch64
HVF and x86-64 TCG with packaged OpenSSH 9.9p2 and kernels from `14021c7db`.
Each guest verified three passes and three failures in the aggregate export,
the fixed fields in the raw journal, and the absence of check records from
denied requests and automatic validation. The native event compatibility
test, 15 journal tests with heap tracking, and four administrator CLI and
authorization test files passed.

The first x86-64 attempt failed the existing occupied-listener startup check
during high host load. A fresh run of the same fixture passed. The archive
retains all attempts, staged package files, hashes of generated C and guest
executables, and serial and QMP logs. It matched every byte, path, type,
mode and link target in the retained workspace.

The archive is
`~/.local/state/vinix/section18-ssh-check-journal.fLUK6j/managed-ssh-check-journal.tar.gz`.
Its SHA-256 is `9a3183ec56690b049811b1c6c150ef9ca234e4c057608b967569fff3830ecda8`.

### Startup readiness qualification

The baseline supervisor at `7c8200961` reported a successful start with an
occupied port when the packaged daemon was delayed for one second. The
updated supervisor in `e0d65a239` waited for the real daemon, ignored a
readiness datagram from a different root PID, and reported the exit status
after removing both control sockets.

The updated two-boot fixture passed on AArch64 HVF and x86-64 TCG with packaged
OpenSSH 9.9p2 and kernels from `14021c7db`. It verified both address families
at startup, reload and boot, an authenticated session across reload, and
the saved configuration and host identity across reboot. All four native
administrator CLI and authorization test files passed.

The retained baseline and two passing guest workspaces include staged packages,
input hashes, generated C, executables, and serial and QMP logs. The verified
archive matched all bytes, paths, types, modes and link targets. The archive
is `~/.local/state/vinix/section18-ssh-readiness.3mXgf7/managed-ssh-readiness.tar.gz`.
Its SHA-256 is `65fe5419ce3bac7f53b92a57d00ef441d8918c062819575cb37c55baf8e49695`.

### SSH status JSON qualification

Revision `fc4615088` passed the full two-boot fixture on AArch64 HVF and
x86-64 TCG with packaged OpenSSH 9.9p2 and kernels from `14021c7db`. Both
guests verified all four listener and saved-profile combinations, one exact
JSON object over a host-key-pinned SSH login after reboot, an audit record,
and refusal for an ordinary account or an unsafe profile. All five native
administration and authorization test files passed. The production account
stager installed static `vinix-admin` and `vinix-system` and the exact shipped
action on both targets.

The first AArch64 run exposed a fixture assumption about which stream carries
the unsafe-profile diagnostic. The replay checked the diagnostic and exit
status as returned by the existing authorization wrapper. Both initial x86-64
runs reached the guest before their 120-second deadline. The full x86-64
replay passed with the extended two-boot deadline.

The verified archive matched the complete retained workspace, including both
replays, earlier attempts, staged binaries, input hashes, and serial and QMP
logs. It is `~/.local/state/vinix/section18-ssh-status-json.8zEIQC.tar.gz` with
SHA-256 `4b8cb81ade3fc8481278c4cdc7b565fe95ad1fd198b9ef44e20fd94ee62fa014`.
