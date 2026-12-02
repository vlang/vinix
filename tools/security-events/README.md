# Security events: the kernel's record of decisions, kept

The kernel records what it decided about who may do what
([`kernel/security/events.v`](../../kernel/security/events.v)), and
`vinix-security-events` keeps that record on disk. This is beside the
[seccomp record](../security-audit/README.md), which holds system calls a
filter asked to have recorded; the two share a boot identity and nothing
else.

## What is recorded

| Kind | When | `arg`, `label` |
| --- | --- | --- |
| `policy` | Every [privileged operation](../../docs/security.md), allowed or refused: mount, unmount, host and domain name, clock, restart and power off, securelevel, giving the seat. | The selector, e.g. `system/hostname/set`. |
| `mac` | A mandatory domain refused an object. | Domain, object type and access packed in `arg`; `object` or `block-device`. |
| `seat` | A device of the seat refused to a process that does not hold it; the seat given to a login session. | The device's name; or the session and `seat-given`. |
| `login` | A login session began. | The uid that logged in. |
| `identity` | A change of user or group ids refused. | `setid`. |
| `signal` | A signal to someone else's process refused (not signal 0). | The target's pid; `kill`. |
| `network` | A bind to a port below 1024 refused. | The port; `bind`. |
| `file` | A hard link to a file the caller could neither own nor read and write refused. | The file owner's uid; `link`. |
| `service` | What a trusted service reports of its own decisions. The authentication service reports every one. | The reporting service's pid; the service's text, e.g. `auth:verify_sam:denied`. |

Every record carries the process and thread, the real and effective uid,
and the **login**: the uid that logged in and the number of the login
session ([`docs/accounts.md`](../../docs/accounts.md#logins-the-kernel-knows)).
The login is set once and survives every change of ids, so a refusal can be
traced to the person who logged in whatever the process had become by then.
A process of the system has no login. A `service` record is about the
process the service names -- its caller -- with that process' ids and login
at the time of the report, not the service's.

What is not recorded: ordinary permission failures on files (`EACCES` from
mode bits would drown everything else), pledge and unveil violations,
capability checks other than the ones above, and anything a confined domain
was allowed.

## The kernel's side

`/proc/security_events` is a snapshot of the newest 256 records, numbered
from 1 since boot, with a header saying how many there have been and how
many were overwritten. Reading it needs root, `CAP_AUDIT_READ`, the initial
user namespace and no mandatory confinement -- the rule of
`/proc/security_audit`. Producers never allocate and never wait for a
reader.

A service reports by writing one line, `<pid> <0|1> <label>`, as root with
`CAP_AUDIT_WRITE`, outside any login and any confinement. A label is at most
40 printable characters; anything else in it becomes `_`.

## The collector

The desktop image starts continuous collection during desktop boot. An
administrator can run these commands locally or through an SSH terminal
with the same authentication and audit rules as other `vinix-admin` actions.

    vinix-admin services audit-status
    vinix-admin services audit-status-json
    vinix-admin services audit-flush

Status reads one kernel snapshot and reports aggregate fields. `log-through`
shows the last sequence covered by an event or a gap in this boot's log.
`pending` counts sequences past that watermark at the time of the sample.
`kernel-overwritten` counts every record that left the ring, including
records collected before they rolled out. `collector running` means a background
collector currently holds the private lock. The lock survives in-place restarts,
excludes a second background collector, and is released when the process exits.
An unlocked file left after an exit yields `collector stopped`.
Flush appends and syncs the sample before printing the updated watermark.
Records generated after that sample are collected on a later pass, including
the flush action's own outcome.

### JSON status

`vinix-admin services audit-status-json` writes one JSON object on success.
It uses the same audited authorization and sampling logic as `audit-status`.
Its fields are `version` (currently `1`), `boot_id`,
`collector_running`, `kernel_total`, `kernel_retained`, `kernel_overwritten`,
`log_through`, and `pending`. `log_through` is `0` if no saved cursor applies
to this boot. `pending` is `kernel_total - log_through`.
The output contains aggregate counts and the boot identifier. Reading status
does not create the log directory or append to the security event log.

Root can also read this status with `vinix-security-events --status-json`.

### Continuous collection

Root can run `vinix-security-events --once` for a quiet pass or
`vinix-security-events` for continuous collection on another root. In
continuous mode it reads at most 256 KiB per snapshot, four times a second.
After 32 polls it reloads the running executable in the same process and
picks up its cursor from the private log. This resets the heap of the static
collector and applies changes from `/etc/vinix/audit.conf`. Each pass appends
new records to `/var/log/vinix-audit/events.log` and syncs the file
before it counts a record as kept. Collectors and flush requests serialize
each append and rotation using the private log directory. On a system image
that directory is root-owned with mode `0700`.

    event boot=<id> seq=412 ns=<since boot> collected=<unix time> kind=network result=denied pid=311 tid=311 uid=1001 euid=1001 login=1001 session=4 arg=80 label=bind
    loss boot=<id> first=6 last=149 count=144 collected=<unix time>
    boundary boot=<id> previous=<id> collected=<unix time>

- A record is written once. A collector that restarts reads the end of its
  own log and goes on from there; a line that was never finished (a kill, a
  power cut) is not counted, and what is appended starts on a new line.
- A **gap** -- records the kernel overwrote before they were read -- is
  written as a `loss` line with the exact numbers. A log never implies that
  nothing happened where something was missed.
- `collected` is the collector's clock when it read the record: not when
  it happened (`ns` is, on the kernel's monotonic clock) and not a time to
  trust more than the machine's.
- The directory must be root's and writable by nobody else, the log a
  regular file with one name, root's, mode 0600. Anything else is refused,
  not written into.

### Retention

`/etc/vinix/audit.conf`, root's:

    max_bytes = 4194304     # set the log aside when it has grown past this
    keep_files = 8          # how many set-aside logs to keep
    max_age_days = 90       # delete set-aside logs older than this; 0: never

Those are the defaults. A log is set aside as `events.log.1` at the pass
after the one that outgrew it, the others moving up a number; what is past
`keep_files` or older than `max_age_days` is deleted. Deleting evidence is a
decision, and these three numbers are the only place it is made.

## Limits

- Root can change or delete the log. This is a local record, not a
  tamper-evident one: there is no chaining, no signing and no copy elsewhere.
- Between two passes the kernel keeps 256 records. A burst larger than that
  is partly lost, and said to be.
- Logs survive a reboot when the filesystem backing `/var/log` persists.
- The log's lines are this tool's own format, not Linux's audit format;
  `ausearch` and its like do not read it.

## Tests

`eventcore/core_test.v` covers the snapshot parser (with malformed and
random input), what counts as new, gaps, reboots, resuming from a log and
the settings. `iotest/io_test.v` runs the built collector against snapshots
in a file: once-only writing, setting aside and deleting, half a line, and
what it refuses. It also checks aggregate status, duplicate collector refusal,
concurrent flushes, and watermark recovery after an interrupted rotation.
The JSON check covers the same liveness and watermark rules, including a
saved cursor from an earlier boot.
The `audit` scenario of [`tests/accounts`](../../tests/accounts/README.md)
boots a kernel and checks the real stream, collector and authenticated
administrator commands.

The desktop boot fixture runs the actual desktop init and installs an
observer in place of the graphical session manager. The observer generates
one privileged event, checks its presence and privacy in the log created by
init's collector, and checks that the collector reports running.

```sh
v -path '@vlib|@vmodules|.|tests/hardware-platform' run tests/security-events-boot/run.v \
    x86_64 /path/to/kernel /path/to/collector /path/to/alpine/bin/busybox /path/to/new-state
```

For AArch64, pass `aarch64` and the linked native desktop init in place of
BusyBox. The fixture stages the matching musl loader when the supplied
BusyBox has one next to its Alpine root's `bin` directory.

## Qualification

The operator commands landed in `9722d4915`. The `audit` and `admin` scenarios
passed on AArch64 and x86-64 QEMU, including the final lock change in
`4cf91a4c9`. The guests checked help, privilege refusal at the CLI and daemon,
aggregate output, record retention and caller attribution. The account
stager produced a static collector for each architecture.

The native collector tests covered concurrent flushes, interrupted rotation
and refusal of an accessible lock directory. The authentication log test
passed 35 runs with eight writers and 800 records per run after moving its
lock to the private directory.

The source patches, host tests, staged tools and QEMU workspaces are archived
at `~/.local/state/vinix/section18-audit-control.NDFCWx/audit-control.tar.zst`.
SHA-256 `c6f935be65b6911128e9718fa778449ef8d35bf999f0932e4c2ce46172796ab5`. A full comparison of decoded bytes and entry metadata
against the source workspace passed.

### Desktop boot qualification

Revision `70a987172` passed the desktop boot fixture on AArch64 and
x86-64 in QEMU. The real init started collection before launching the
observer in the graphical manager's place. The observer found its boot
event in the root-owned `0600` log. The `audit` and `admin` scenarios
also passed on both architectures. The audit scenario observed continued
collection after moving the running executable and allowing it to reload
the same inode.

Native tests checked overlong snapshots, configuration reload, rotation
and uninterrupted sequence numbers. Peak resident memory was 10,352 KiB
over 60 measurements with a full 256-record ring.

The source, native logs, boot init and guest workspaces are archived at
`~/.local/state/vinix/section18-security-events-boot/collector-boot.tar.zst`.
Its SHA-256 is `b3052ddf5a209b785ca2e0d5c1f3045304673b1fb483a8307754ba53c3a51cda`. The decoded archive matched the complete
source workspace's bytes, paths, modes, types and link targets.

### Collector status qualification

Revision `a9107c471` passed the `audit`, `admin`, and desktop boot scenarios
on AArch64 and x86-64 QEMU. An authenticated administrator saw the collector
running. Both guests kept that status across in-place restarts, refused a
second collector and reported stopped after termination. Both desktop init
programs started a collector that reported running and persisted the observer's
event. Native tests also passed, with peak resident memory of 10,320 KiB
over 60 measurements with a full 256-record ring.

The staged tools, source patch, boot input digests and full workspaces are in
`~/.local/state/vinix/section18-audit-liveness/collector-liveness.tar.zst`.
Its SHA-256 is `66899226c153e7d5914f36ca86625fcebf3c4dfdfc346f9bc85b515f8d021104`.
A full comparison of the decoded archive verified every path, file's bytes,
type, mode and link target against the original workspace.

### Collector JSON status qualification

Revision `789c2e727` passed the `audit` scenario on AArch64 HVF and x86-64 TCG
with kernels from `14021c7db`. An authenticated administrator read one JSON
object with the current boot, consistent sequence counts, and running or
stopped state. The guests checked authorization, liveness across in-place
restarts, and caller attribution. The native tests checked exact JSON with a
missing log, recovery from a rotated slot, and reset of the watermark when the
saved cursor came from another boot. All seven native test files passed.

The original guest fixture expected the complete authentication label in the
kernel stream. Both replays passed after the fixture checked the kernel's
40-byte label separately from the full caller and outcome in the private
authentication log.

The production account stager copied the exact shipped action and built the
static administrator and collector binaries for both architectures with
`--include-security-events`. Both desktop init fixtures started those collector
binaries, reported them running, and recorded a private event.

The archive matched the complete retained workspace, including the original
attempts, final account and desktop boot runs, binaries and input hashes. It
is `~/.local/state/vinix/section18-audit-status-json.hlHeTi.tar.gz` with
SHA-256 `758fa408433531d3b0b2f7cb114522b7408da48f50e89786c1696242d9b0aad1`.
