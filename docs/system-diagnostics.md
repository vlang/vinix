# System diagnostics

Vinix desktop images install `vinix-diagnostics`. The command reads the
system journal for root and the current user's session journal for ordinary
accounts. Root can select its own session journal with `--session`.

```sh
vinix-diagnostics show
vinix-admin diagnostics tail 20
vinix-diagnostics tail 20 --current-boot
vinix-diagnostics export > diagnostics.json
vinix-diagnostics show --system
vinix-diagnostics show --session
vinix-diagnostics show --system --current-boot
vinix-diagnostics export --current-boot
vinix-diagnostics follow 15 --system --current-boot
vinix-admin diagnostics follow 15
vinix-diagnostics kinds
vinix-diagnostics follow 15 --current-boot --component sshd --kind service_reload_failed
vinix-diagnostics export --system --current-boot --component sshd
```

`show` displays schema version 1 JSON Lines records, in journal order. Each
record carries an event type, component identifier, Unix time, monotonic
uptime in milliseconds, and any applicable process ID and numeric detail.
On supported kernels new records also carry `boot_id`, the UUID in
`/proc/sys/kernel/random/boot_id`. Security event and seccomp audit snapshots
print the same UUID without hyphens. The UUID stays fixed when the wall clock
changes and changes at the next kernel boot.
For a signal death, the detail is the signal number. For an unsuccessful
ordinary exit, it is the exit code. `service_exited` gives the wait status
as seen by the supervisor. A `service_started` record means that its
guardian was spawned, and a `service_stop_timeout` means that supervision
escalated from termination to killing its process group.

Use `tail N` to select the most recent matching records from the same retained
snapshot. Choose a decimal count from 1 to 256. The command applies all filters
before selecting the records, then emits them in journal order with the same
JSON Lines schema as `show`.
`vinix-admin diagnostics tail N` reads up to `N` records from the caller's
default journal. Use `vinix-diagnostics tail` for filters or explicit scope
selection under the same journal permissions.

For session services, `service_restart_scheduled` gives the backoff in
milliseconds. `service_restart_exhausted` gives the count of exits and
spawn failures that exhausted the budget. The PID is zero when the guardian
could not start.
One minute of actual running time replenishes the automatic restart budget.
An intentional stop leaves no restart event.

Root's `/var/log/vinix-diagnostics` records the start of desktop boot,
graphical manager startup failures and abnormal greeter/compositor exits.
The boot helper observes the console entering graphics mode. It reports
a missing first frame at 45 and 90 seconds while the console is observable
and records a probe failure if the console does not supply a mode. The
existing ARM watchdog can still request a kernel thread dump on the console.
An account's `$HOME/.vinix-diagnostics` records lifecycle events for the
services managed by its session broker and failures of applications started
by the compositor over its native application protocol or hosted X11 bridge.
The compositor also records approved screen shares and changes in viewer
control with component `screen-share`.
[Sharing activity](remote-screen-sharing.md#review-sharing-activity)

### Collect installed desktop readiness

After the root boot probe observes the first frame, it publishes the current
kernel boot UUID in `/run/vinix-installed-ready`. The protected, read-only stamp
lets an ordinary SSH account collect the installed-slot receipt while the
system journal stays private. The packaged init clears the previous boot's
stamp before starting desktop services because the installed runtime
directory lives on the system disk.

```sh
vinix-diagnostics installed-ready "$challenge"
```

The command uses the same measurements as the administrator's installed
readiness report. An eligible disk-only boot without a stamp returns status
75 and an empty stdout. An invalid measurement, an unsafe stamp, or a stamp
from a previous boot returns status 1. A successful command writes one JSON
receipt for the supplied challenge.

The managed OpenSSH listener reports to the system journal with component
`sshd`. The supervisor records the listener PID after it passes its startup
check. It records the wait status when the listener exits, including exits
during a status request or an administrator stop. A forced shutdown adds
`service_stop_timeout` when the supervisor sends SIGKILL. A failed start
records `service_start_failed` with zero for the PID and detail. Reload records
carry the listener PID. `service_reload_requested` means the kernel accepted
the supervisor's SIGHUP.
`service_reload_failed` has detail 1 for failed configuration or key validation
and 2 when the supervisor could not signal its listener. An explicit authorized
`vinix-admin services ssh-check` records `service_check_passed` or
`service_check_failed` with zero for the PID and detail. Startup and reload
continue to report their lifecycle outcomes. The authorization audit records
the actor and outcome. System export includes only the aggregate event counts.
[Managed OpenSSH verification](../tests/network/managed-ssh/README.md)

The IPv4 trial watchdog writes one outcome for each completed trial under
`ipv4-trial`. The fixed event kinds count confirmation, explicit cancellation,
deadline restoration, supersession and restore failure separately. The
outcome rows omit network settings and fingerprints. The same supervisor
writes a `service_exited` event with its wait status.
[Managed IPv4 trial and recovery](managed-ipv4.md#try-a-live-profile-with-automatic-recovery)

The compositor records a signal or nonzero exit when it has the child's
wait status before sending cleanup signals. A child still running after the
compositor's request write, response read or shutdown deadline produces
`application_request_timeout`, `application_response_timeout` or
`application_exit_timeout`. The record identifies the installed application
and its PID. The numeric detail is the deadline in milliseconds. A timeout
requires an expired deadline and a surviving child.
The compositor closes the affected window's channel and reaps the child,
escalating termination when the child ignores the initial signal.

The hosted X11 bridge sends the wait status of its direct application or
launcher to the desktop through a private pipe. The desktop records a crash
or nonzero exit observed before bridge shutdown, using the installed app
identifier or `hosted-package` for a signed package launch. A bridge failure
without an application report uses `x11-host`. Reports contain no package
arguments, document paths, or X11 authority data. Older bridges can still
launch apps. They provide only their own exit status. A quiet X11 surface
alone is insufficient to determine whether an application has hung.

A bridge with health reporting enabled announces a private nonblocking
request channel after startup. The desktop sends one probe at a time. The
bridge acknowledges it after an `XSync` round trip on its authenticated X
server connection. If the bridge is still alive and the reply is absent
after five seconds, the session journal records `application_response_timeout`
with component `x11-host`, the bridge PID, and `5000` as the detail. A delayed
reply permits the next probe ten seconds later. An unannounced older bridge,
normal window closure, or a vanished channel starts no new deadline.
This measures the bridge and its X server connection. A hosted application
can stall while the server continues to respond.
[Xlib output buffer and synchronization](https://xorg.freedesktop.org/archive/current/doc/libX11/libX11/libX11.html#Handling_the_Output_Buffer)

For a visible hosted window that advertises `_NET_WM_PING`, the bridge checks
for a matching reply while it continues to confirm X server progress. If the
client misses five seconds, the journal records one
`application_response_timeout` for its hosted component with PID `0` and
detail `5000`. A valid reply resumes monitoring. Window replacement, closure,
and interrupted X server progress cancel a pending deadline.
[Hosted application responsiveness](../tests/wine-host/README.md#hosted-application-responsiveness)

Each scope keeps at most two 256 KiB journal files. The directories are
mode `0700` and the files are mode `0600`, with owner and link checks on
open. Interrupted records are skipped. A read uses a bounded snapshot of
both files. The journal survives boots when its backing filesystem does.
If the directory, file, or lock is unavailable, the producer reports the
failure locally and continues.

`follow SECONDS` streams private JSON Lines records appended after the
command opens the journal. Choose a duration from 1 to 30 seconds. Each
record is flushed to standard output as it is read, including when piped
over SSH. The reader continues in journal order across rotation. If the
retention limit removes its place in the stream, the command exits with an
error on standard error. With `--include-retained`, the command first
streams matching records from the two retained files in journal order. It
then follows new records for the requested duration from that same snapshot.
The `vinix-admin` form follows the caller's default scope. Use the direct
command for replay, explicit scope selection, or boot filtering.

```sh
vinix-diagnostics follow 15 --current-boot --include-retained
```

`--current-boot` limits `show`, `tail`, `follow` and `export` to records with
the current kernel UUID and requires that UUID to be readable. Untagged records
are available in unfiltered reads.

`--kind KIND` selects one event type in `show`, `tail`, `boots`, `follow` or
`export`. Use `kinds` to list the accepted names. Those commands also accept
`--component NAME` to select an exact component identifier. Each selected
record must match every supplied filter. Journal
permissions apply before records are read. With no matches, `show`, `tail`
and `follow` emit no records, and `export` returns an empty events array.

`export` emits only a schema version and aggregate counts by event type for
matching records in the selected scope. The report omits the selected
component name, times, boot identifiers, paths, exit codes and process IDs.
Kernel messages, command arguments, environment
variables, application stdout and credentials are outside the journal schema.
Application reports come from the desktop's owned process channels.

Add `--last N` to `export` to count the newest matching retained records
in journal order. Choose 1 to 256. The command applies the scope, boot,
uptime, kind and component filters before choosing the newest records from
both retained files. The output uses the same count-only JSON schema.
`vinix-admin diagnostics export-last N` uses the caller's default journal.

```sh
vinix-diagnostics export --current-boot --component sshd --last 20
vinix-admin diagnostics export-last 20
```

## Filter by boot and uptime

Run `vinix-diagnostics boots` to find the boot UUIDs in the caller's retained
journal. Root defaults to the system journal. Other accounts default to their
session journal. `vinix-admin diagnostics boots` uses that same default
scope. Use `vinix-diagnostics boots` to pass options. `--system` requires
root, and `--session` selects the caller's session journal.

The version 1 JSON object lists each tagged boot and its record count.
Boots appear in the order of their first matching record across the
rotated and active journal files.
Use `--kind KIND` and `--component NAME` to find boots that contain matching
events. `untagged_records` counts matching legacy records without a UUID.
An inventory with no matches has an empty `boots` array and zero untagged
records. Counts cover the same retained snapshot as `show`. The inventory
contains no per-record timestamps, component names or process IDs. Use the
count-only `export` command for a report without boot identifiers.

Use `--boot-id UUID` with `show`, `tail` or `export` to select one retained boot.
Copy the lowercase, hyphenated `boot_id` from `boots` or the private journal.
Use one boot selector per command.

With `--current-boot` or `--boot-id`, `show`, `tail` and `export` accept an inclusive lower bound
`--uptime-from-ms MS`, an inclusive upper bound `--uptime-to-ms MS`, or both.
The numbers match `uptime_ms` on each record. Use up to 19 decimal digits
for a value between `0` and `9223372036854775807`. The lower bound must be
at most the upper bound. Equal bounds select records with that exact uptime.
The other journal filters and scope permissions still apply. Export returns
counts by event type for the selected interval.

```sh
vinix-admin diagnostics boots
vinix-diagnostics boots --system --kind service_reload_failed --component sshd
vinix-diagnostics show --system --current-boot --uptime-to-ms 90000
vinix-diagnostics show --system --boot-id "$previous_boot_id"
vinix-diagnostics export --boot-id "$previous_boot_id" --kind process_crash \
    --uptime-from-ms 60000 --uptime-to-ms 120000
```

## Inspect a process or thread

Use `inspect` for a single observation of a native, hosted or unsupervised
process. Select the process leader by default or supply one of its thread IDs.

```sh
vinix-diagnostics inspect 2471
vinix-diagnostics inspect 2471 --thread 2476
```

The command prints a version 1 JSON object with `pid`, `tid`, `threads` and
the sampled scheduling `state`. `syscall_number` gives the architecture's
call number when a stable in-flight sample is available.
The state and the syscall are sampled separately. A sleeping task can have
no published syscall, and a sleeping state alone is normal for much software.

The command uses the kernel's existing process-inspection credentials,
namespace, mandatory access and dumpability checks. It keeps the selected
task's syscall descriptor open across collection. The kernel rejects a
sample if the task exits, exec replaces it or its number is reused. Inspect
prints only the listed fields and erases the temporary raw read buffers. Its
output stays separate from the diagnostic journals and aggregate exports.
[Process inspection on Vinix](../tests/process-inspection/README.md#blocked-syscall-snapshots)

### Observe a task over time

Use `observe` to investigate a suspected stall. It takes an initial snapshot,
then samples the same task once per second for the requested 1 to 30 seconds.

```sh
vinix-diagnostics observe 2471 5
vinix-diagnostics observe 2471 --thread 2476 5
vinix-diagnostics observe 2471 --thread 2476 5 --stack
vinix-admin diagnostics observe 2471 5
```

The version 1 JSON report contains a `samples` array. Each entry has an
`elapsed_ms` timestamp relative to the start of the observation and a `task`
object in the same format as `inspect`. Repeated sleeping samples with the
same syscall number can help identify a wait. Normal idle tasks can also show
that pattern.

Add `--stack` to capture the user stack at each interval on kernels with
`/proc/PID/user_stack` support. Each sample includes a `stack` object in the
same format as the standalone `stack` command. Resolve all the stacks offline
from the complete observation using stable executable maps and pinned ELF
bytes. The syscall and stack are consecutive reads and the task can run between
them. The command samples the task without pausing it.
[Offline symbolization](user-stack-symbolization.md#resolve-a-task-observation)

Each sample rechecks access through the original task descriptors. If a sample
fails because the target exited, replaced its image, or became inaccessible,
the command fails without printing a partial report. The samples stay out of
the diagnostic journals and aggregate export.

### Sample a user stack

Use `stack` when investigating a blocked process or thread. It needs a kernel
with `/proc/PID/user_stack` support and uses the same credentials as its caller.

```sh
vinix-diagnostics stack 2471
vinix-diagnostics stack 2471 --thread 2476
vinix-admin diagnostics stack 2471
```

The version 1 JSON object reports `pid`, `tid`, `status` and `frames`.
`sampled` gives up to 16 hexadecimal instruction addresses in walk order,
starting with the user program counter saved at syscall entry. `running` means
the kernel had no stable in-flight sample. `unavailable` means it could not
validate the initial frame. Both outcomes give an empty frame list.
The walk is best effort and may stop early when the program omits frame
pointers or a frame is unreadable. The command prints to the caller's output
and keeps the addresses out of journal records and aggregate export. Use the
offline symbolizer with the map and exact ELF bytes from the sampled process
to resolve addresses to function names and offsets. With embedded DWARF,
`--source-lines` adds file, line and column.
[Kernel stack sampling](../tests/process-inspection/README.md#blocked-user-stack-samples) · [Offline symbolization](user-stack-symbolization.md)

### Review recent process failures

```sh
vinix-diagnostics failures
vinix-admin diagnostics failures
```

The command lists recent signal deaths and nonzero exits, including programs
started outside Vinix supervision. The version 1 JSON report gives each PID,
its boot-local `accounting_id`, uptime in milliseconds, and the signal or exit
code. The kernel keeps the latest 256 process exits across the system for the
current boot and filters the snapshot using the caller's process-inspection
permissions. A signal can reflect an intentional stop by another process.
Only the local command's output contains this report.

### Export process failure counts

```sh
vinix-admin diagnostics export-failures
vinix-diagnostics export-failures --uptime-from-ms 12000 --uptime-to-ms 18000
```

The version 1 JSON contains the total `nonzero_exits` and a `signal_deaths`
list with counts by signal number. The command uses the caller's existing
process-inspection permissions and the current boot's retained exit ring.
The direct command accepts either or both inclusive uptime bounds in decimal
milliseconds. The administrative alias summarizes all accessible retained
exits. The export contains only counts and signal numbers.

### Read retained user crash stacks

```sh
vinix-diagnostics crashes
vinix-admin diagnostics crashes
```

The kernel samples a dumpable process before releasing its address space
when an unhandled userspace CPU exception or a process-killing seccomp
filter verdict ends it. This also works for programs launched outside
desktop supervision. For a seccomp process kill the report gives signal
31 (`SIGSYS`) and starts at the rejected syscall instruction. For a CPU
exception the first address comes from the saved userspace instruction
pointer. The readable frame chain can contribute up to 15 more validated
executable addresses from resident pages. The kernel applies the dumpability
requirement to every record, including those read by root.

The read-only command returns version 1 JSON. Each record contains the
PID, signal, boot-local `accounting_id`, uptime in milliseconds, and the
addresses. Use the accounting ID to match a record to the exit summary.
The same process-inspection coverage applies on every read, including UID,
PID namespace and mandatory-domain checks. Records share the kernel's
256-entry boot-local exit ring. The address lists appear only in this local
report. The best-effort frame walk can return just the initial address.
To resolve the addresses after exit, save the process status, executable
maps, boot ID and exact ELF files before it faults. [Resolve a retained crash stack](user-stack-symbolization.md#resolve-a-retained-crash-stack)

### Export user crash counts

```sh
vinix-admin diagnostics export-crashes
vinix-diagnostics export-crashes --uptime-from-ms 12000 --uptime-to-ms 18000
```

The version 1 JSON has a `signals` list with one `signal` and `count` pair
per observed signal, in ascending signal order. The command counts records
from the same permission-filtered crash table as `crashes`. Each count
covers the caller's retained samples from the current boot. The direct
command accepts either or both inclusive uptime bounds in decimal
milliseconds. The administrative alias covers the entire retained table
visible to the caller.

The export omits addresses, process identifiers and timestamps. An empty
`signals` list means no accessible samples match the requested window.
Use `export-failures` to include other retained signal deaths and nonzero
exits.

## Verification

Run the journal's native tests and the desktop service integration suite.

```sh
v -cc clang -gc none -manualfree -d track_heap -stats \
  -o /tmp/vinix-diagnostics-test desktop/diagnosticlog/store_test.v
v -nocache run desktop/tools/test-services.v
```

Run the tail command against a private fixture on a native host as an ordinary
user.

```sh
v -cc clang -gc none -manualfree -enable-globals \
  -path '@vlib|@vmodules|.|tools/accounts' \
  -o /tmp/vinix-diagnostics desktop/services/diagnostics
v -cc clang -path '@vlib|@vmodules|.' \
  run tests/diagnostics/tail-native.v /tmp/vinix-diagnostics
```

The QEMU fixture exercises the production CLI and boot helper alias against
the real kernel. It verifies first-frame detection using the console graphics
mode transition and checks that the ordinary account can read the boot stamp
while retaining its write and journal restrictions. The live filesystem
refuses an installed-slot receipt. The fixture also confirms
that local reports and export preserve their respective scopes.

```sh
v -nocache -path '@vlib|@vmodules|tests/hardware-platform' \
  run tests/diagnostics/run.v --arch aarch64 --kernel /path/to/kernel --scenario diagnostics
```

Use `--arch x86_64` and an x86_64 kernel for the same scenario on amd64.
The controller uses the [hardware test compiler and emulator options](../tests/hardware-platform/README.md).

Use `--scenario process-diagnostics` with a kernel that supports blocked
syscall and user-stack snapshots. The guest samples a pipe-blocked process
and thread as UID 1000, checks a stopped process and verifies permission
refusal for a root-owned process and a same-user process with dumpability
disabled. It also checks exited-task refusal, compares the frames with the
corresponding kernel sample, and checks that stack collection leaves aggregate
export unchanged. The syscall summary omits registers and arguments. The guest
also verifies that the retained failure report gives the ordinary account its
reaped signal and nonzero exit, excludes normal, foreign-owned and non-dumpable
exits, and keeps the aggregate journal private. It checks crash counts by
signal, exact inclusive uptime bounds and refusal of a scope override.

Use `--scenario syscall-policy-crash` with a matching kernel and diagnostics
utility to test the seccomp stack. The ordinary account's fatal process-kill
report starts at the actual syscall instruction and shares the exit report's
accounting ID. The fixture checks an ineligible foreign process, a
non-dumpable process, a thread-only filter kill and a user-sent `SIGSYS`, and
compares aggregate journal export before and after. The crash export counts
the eligible process kill for the caller.

The `syscall-policy-crash`, `process-diagnostics`, and `diagnostics` guest
scenarios passed on AArch64 HVF and x86-64 TCG with both kernels built from
the changes in `14021c7db`. Five native diagnostics and admin test files
passed, and the four diagnostics test files also passed with sanitizers.
The kernels, test inputs, guest logs, and source patch are retained in
`~/.local/state/vinix/section18-seccomp-crash.4nCGcN/proof`. The verified
`proof.inventory.json` beside that directory has SHA-256
`6156124730a166e63168e448ca48ef37c946599f930cb104169a1b191389d624`.

Before stack sampling was added, `process-diagnostics` and `diagnostics`
passed on AArch64 HVF and x86-64 TCG on December 1, 2026. The userspace
source base was `b7a4e8087`.
The retained workspaces contain the tested source patch, kernels, build
outputs and serial logs. Their verified inventory receipts are stored beside
each workspace under `~/.local/state/vinix/`.

| Architecture | Workspace | Inventory receipt SHA-256 |
| --- | --- | --- |
| AArch64 | `pdi18a4` | `d06e4e854f5f99e545e99710938c6344954cc32aa43d16d9c758210dd141da52` |
| x86-64 | `pdi18x4` | `1325ada179bd2ea8f0e19de276e5b39997553df90c9fb8447bceb08984cb4631` |

Both scenarios passed again with stack reporting in `c69c7fb04` on
AArch64 HVF and x86-64 TCG. The four focused host tests passed under
AddressSanitizer and UndefinedBehaviorSanitizer. The QEMU runs used the
previously qualified stack-sampling kernels, and each ELF matched its
retained kernel checksum. The complete runner workspaces and host sanitizer
log are in `~/.local/state/vinix/section18-diagnostic-stack/stack-diagnostics-workspace.tar.gz`.
The archive was compared with the original workspace and has SHA-256
`a3599bc3dfb53e6d39dfc84a12f31df33f7b2c22b60713aad28e2accd12082ea`.
[Kernel qualification](../tests/process-inspection/README.md#blocked-user-stack-samples)

Revision `f70ddc9b9` added the retained failure report and passed
`process-diagnostics` on AArch64 HVF and x86-64 TCG. The wait-status parser
passed AddressSanitizer and UndefinedBehaviorSanitizer checks. The native
service build and all 92 Activity Monitor host checks also passed. The
AArch64 Activity app was cross-compiled and published after the app builder
used `TMPDIR` for its large temporary source tree.

The complete runner workspaces, source changes, host logs and published
Activity executable are in
`~/.local/state/vinix/section18-retained-failures/retained-failure-workspace.tar.zst`.
The saved archive was decoded and its contents matched the original
workspace. Its SHA-256 is
`90240657e5e798a8a3b42a2c05914ef01eb042de5c0dfb05599de30c0976ec55`.

The retained crash stacks in revision `85ad0193e` passed
`process-diagnostics` and `diagnostics` on AArch64 HVF and x86-64 TCG.
The guests matched the initial address to the faulting function and the
accounting identity to the retained exit summary. An ordinary account only
saw its own eligible crash. Non-dumpable processes, including one queried
by root, and the same signal delivered asynchronously produced no stack.
The aggregate journal output was compared before and after the checks. The
AArch64 breakpoint produced seven validated frames and the x86-64 illegal
instruction produced one. All three native diagnostics test suites passed.

The verified complete workspaces, kernel ELFs, generated C, source patch,
and logs are in `~/.local/state/vinix/section18-crash-stack/crash-stack.tar.zst`.
The decoded archive matched every source workspace entry and its metadata.
The compressed SHA-256 is
`c4b7089f0825819c4f692ddde90f6cf6cb39c78d152d3476d603f1eb06f30190`.

The desktop's app-process integration fixture also has an
`--app-diagnostics-integration` mode. It launches real children that die,
fail or stop communicating at selected points. It checks that a successful
close, an application error reply and a closed pipe alone produce no failure
report. It verifies the journal and redacted counts after automatic cleanup.
The host app-process integration in `desktop/tools/test-new-utilities.sh`
runs these checks. When a static Linux build of the same fixture is available,
set `VINIX_APP_DIAGNOSTICS_BINARY` to its absolute path for the QEMU command
above. The guest requires the app-process assertions to pass as UID 1000.

The hosted desktop fixture in `tests/wine-host/desktop-check.v` launches real
bridge stand-ins through the production launcher and checks crash, nonzero
exit, malformed status, explicit close, missing and delayed probe replies,
older bridges and redacted aggregation. Rebuild `vinix-wine-host` along with
the desktop to use hosted client status and bridge health reporting.
The [Wine host status check](../tests/wine-host/README.md) also exercises the
generated bridge functions with real wait statuses, a closed reader, and an
instrumented Xlib round trip.

On 2026-12-01, both bridge architectures built and the native status check
passed. An isolated desktop fixture linked without sanitizers passed the
hosted diagnostics assertions. The broader Wine host sanitizer run hit the
same null-call fault on the candidate and baseline `b065a3c0c`. The generated
code, ELF files and logs are in
`~/.local/state/vinix/section18-hosted-diagnostics.7FofYi`. The verified adjacent
`.inventory.json` has SHA-256
`536f47fc6df8fc6919d53ab07062877d1366cca6f126c1b0f45e09f1bae13454`.

The bridge health fixture passed on 2026-12-01 with the updated hosted
desktop test under AddressSanitizer and UndefinedBehaviorSanitizer. The
generated bridge check verified the synchronization call and a peer closing
before the reply. Both target bridge binaries built. The generated code,
binaries, and logs are in `~/.local/state/vinix/section18-x11-health.mbHkXX`.
The verified adjacent `.inventory.json` has SHA-256
`aec4cf9c92f17651932eb977ad6d671246d8adf2088a31b0ed2451e1f647d846`.

Native AArch64 and x86-64 guests also ran an authenticated X11 bridge and
`xclock`. A diagnostic test entry drove the desktop's production launch,
health polling and journal code under UID 1000. Pausing Xvfb caused one
round-trip timeout, resuming it let the probe recover, and signaling `xclock`
produced a correctly attributed crash report. The fixture also checked
private-surface cleanup and redacted export.
[Native hosted X11 diagnostics](../tests/wine-host/README.md#native-guest-diagnostics)

The native journal tests passed on 2026-12-01, including zero retained
bytes across 100 repeated reports. The desktop service integration suite
recorded a real supervised process death. The QEMU scenario passed on
both architectures with the guest programs built from this change. The
kernel inputs, media, serial receipts and `SHA256SUMS` are under
`~/.local/state/vinix/section18-diagnostics-arm64` and
`~/.local/state/vinix/section18-diagnostics-amd64`.

The application fixture passed on the host and as UID 1000 under native
AArch64 and x86_64 QEMU. The broader host app suite hit a Files first-build
timeout on both the candidate and baseline `5d887ec00`. The complete retained
workspaces, including the kernels, guest binaries, exact source patch against
that baseline, and host comparison logs, are under `~/.local/state/vinix`.

| Architecture | Workspace | Inventory SHA-256 |
| --- | --- | --- |
| AArch64 | `section18-app-diagnostics-arm64-qualified` | `10588f5c3cc641e5c7ac425c08f742e74144df2ba0c8a35487d3174199dce3a5` |
| x86_64 | `section18-app-diagnostics-amd64-qualified` | `ba7152ed8acf4aacc88ac285527be511ed07a332545a303b41c38f5f05887f91` |

### Task observation qualification

Revision `2d19db05c` passed `diagnostics` and `process-diagnostics` on
AArch64 HVF and x86-64 TCG with the retained `85ad0193e` kernels. Both
guests sampled an ordinary user's blocked process and thread, rejected
a foreign process, and exited without a partial report when the target
disabled dumpability during collection. Aggregate export matched before and
after. Four native test files passed, including duration and arity checks.

The complete runner workspaces, source patch, test logs and kernel digests are
in `~/.local/state/vinix/section18-task-observation/task-observation.tar.zst`.
Its SHA-256 is `2cfb730c2d6358826c3397fd482c1b42807058af143eeef2355237452951aba0`.
The decoded archive matched the workspace's paths, file bytes, modes, types
and link targets.

The standard desktop service builder also staged static diagnostics binaries
for both architectures and installed the boot alias. Its full build outputs,
staged files and checksums are in `desktop-service-staging.tar.zst` beside the
guest archive. Its SHA-256 is
`857a90e6da1b16054b82ed7f5dcb1765608b7e21241aefb57569774ace41fb21`.

### Boot identity qualification

The scoped `b0e1f36bf` change on `c3a878226` passed the `diagnostics`,
`process-diagnostics`, `audit` and `admin` scenarios on AArch64 and x86-64
QEMU. Both guests verified a read-only UUID with offset reads, matched both
security rings, and kept the UUID across a guest wall-clock step. The private
journal retained legacy records, the current boot filter omitted historical
records, and export omitted the identifier. Another AArch64 boot produced a
different UUID. The standard desktop service builder staged both targets.

The first AArch64 run exposed excessive stack use while copying a security
event snapshot. The final kernel reserves one ring copy, with each retained
record initialized by the copy. The archive includes the fault witness, final
disassembly, both kernels, source patch, native tests and guest workspaces.

The decoded archive matched the original paths, file bytes, modes, types and
link targets. It is at
`~/.local/state/vinix/section18-boot-identity/boot-identity.tar.zst`.
Its SHA-256 is `d5ab9d020f562c803d00365e6ff37f944192a4ae6fc5e1f5e0cfae163ee3705e`.

The combined kernel paths from `b0e1f36bf` and the installed-slot change in
`d60707a9e` also built and passed `diagnostics` on both QEMU architectures.
The staged source and binary digests, build logs and complete guest
workspaces are in `combined-slot-kernels.tar.zst` beside the main archive.
The decoded archive matched its original workspace. Its SHA-256 is
`b5e904907db0a775a1989927ae4b1b9b853bb35c38fcccfbdbd64d2980e599af`.

### Live journal qualification

The scoped `c1762fe58` change on `7ec980336` passed native diagnostics and
admin dispatch tests and static production service builds for both targets.
AArch64 and x86-64 QEMU each passed `diagnostics` and
`process-diagnostics` using the retained boot-identity kernels. Root received
one new current-boot record through a pipe while `vinix-diagnostics` was
running. UID 1000 received one new session record via `vinix-admin` and was
denied system follow access. Both runs rejected invalid durations.

Native fixtures checked an initially empty journal, an interrupted append,
a writer holding the lock, ordered delivery across one rotation, and
explicit failure when retention removed the cursor. The manual-free fixture
measured at most 200 retained bytes over 100 append-and-follow samples.
The remaining two bytes per record come from EOF markers in the pinned
V JSON decoder.

The complete final guest workspaces, scoped patch, binary digests and
native and production build logs are in
`~/.local/state/vinix/section18-journal-follow/journal-follow.tar.zst`.
Its SHA-256 is `b580c55cf89accfd25ff6023cec4fe1aa6205b12b6faad090b5f4ebdba9ae8cc`.
The decoded archive matched the original paths, bytes, modes, types and
link targets.

The service builder at `c1762fe58` also staged both static binaries with
`SOURCE_DATE_EPOCH=1796198610` using the updated desktop build tools.
The binaries and build logs are in `fixed-epoch-service-build.tar.zst`
beside the guest archive. Its verified SHA-256 is
`f7267364b1e757a0fbf714be027b61252cb15b67e68d5b613281831d475ff6e2`.

### Stack observation qualification

The scoped `8891ae377` change on `015db9b2e` passed the native diagnostics
suite, six AddressSanitizer and UndefinedBehaviorSanitizer inspection tests
and both static production builds. The fixtures retained an initial
double-free witness and verified the corrected cleanup with the sanitizers.

AArch64 and x86-64 QEMU each passed the `diagnostics` and
`process-diagnostics` scenarios against the retained boot-identity kernels.
Both guests compared consecutive samples from a blocked process and a
separate thread to their kernel frame lists. They also checked that
observations without `--stack` omitted frames, a foreign UID was denied,
and revoking dumpability during an authorized observation left stdout empty.
The diagnostics aggregate export matched before and after the samples.

The source patch, binaries, sanitizer and production logs, and final guest
workspaces are in
`~/.local/state/vinix/section18-observe-stacks/observe-stacks.tar.zst`.
The decoded archive matched the retained paths, bytes, modes, types and
link targets. Its SHA-256 is
`16b7cffdfa366799a7b3d6134a911ac733d1faecb5580b897c8b39412701e957`.

Both scenarios also passed on the paired live IPv4 profile kernels from
`e4fb8cbfc` with the updated admin command table. The kernel patch, table,
digests and complete guest workspaces are in `ipv4-kernel-integration.tar.zst`
beside the original archive. Its verified SHA-256 is
`d3b0242f81aeaa1c931747f84b4cd96145cf9e34dbedbddce63082d0394048a9`.

### Journal filter qualification

The scoped `57c894dec` change on `93894a9f3` passed the native journal and
diagnostics suites, the manual-free heap check and static production builds
for both architectures. The journal fixtures checked that kind selection
still drains matching records in order across rotation.

AArch64 and x86-64 QEMU verified exact component and kind matching against
current and previous boot records. During a follow, the fixture appended
records that matched only one filter and one record that matched both.
Only the last record reached the pipe. Export retained the same aggregate
JSON schema, and UID 1000 could filter its session journal while system
access was denied.

The scoped patch, binaries, guest build and serial logs and host checks
are in `~/.local/state/vinix/section18-journal-filters/journal-filters.tar.zst`.
The guest runner retained generated media only on failure.
The decoded archive matched all retained paths, bytes, modes, types and
link targets. Its SHA-256 is
`1294a33c6ab0799ddc8e5975b1f5af4215fa922f5113560372b7246c3c9f5652`.

### Uptime window qualification

Revision `49a456ef6` passed the diagnostics scenario on AArch64 HVF and
x86-64 TCG with the retained `e4fb8cbfc` kernels. Both guests verified the
inclusive endpoints, excluded previous and untagged boot records at the
same uptimes, and matched the aggregate JSON exactly. UID 1000 selected a
single timestamp in its own session and was denied system journal access
for both commands. The guests rejected malformed, repeated and reversed
bounds, bounds without `--current-boot`, and bounds on `follow`.

The native diagnostic suites and manual-free journal heap checks passed.
The workspace also retains an initial AArch64 run that stopped at the
fixture's boot UUID check with an older kernel. The source patch, guest
binaries, kernel pins and logs are in
`~/.local/state/vinix/section18-diagnostics-uptime.D1KA3j`. Its verified
sibling `.inventory.json` has SHA-256
`4458e66edb958409fafd3cb01a03d30b6c9f0e9071a3a1d570ad1e38f71643d1`.

### Retained boot filter qualification

Revision `aabc6a5cc` passed the diagnostics scenario on AArch64 HVF and
x86-64 TCG with the retained `e4fb8cbfc` kernels. The fixture seeded a
previous boot and an untagged record in the rotated slot, then wrote live
records under the running kernel's UUID. The explicit selector returned
exactly the seeded record at its uptime, and explicit selection of the
running UUID matched `--current-boot`. Export returned only event counts.
UID 1000 could select its session records and received a permission refusal
for both system commands. Both guests refused malformed or conflicting
selectors and explicit boot selection on `follow`.

The four native diagnostics test files and all ten journal tests passed,
including the manual-free heap checks. A native export selected an explicit
UUID with the kernel boot-ID file absent and returned an empty counts array
for an empty journal.

The tested binaries, source patch, logs and kernel digests are retained in
`~/.local/state/vinix/section18-diagnostics-retained-boot.eBBR1W`. The
verified sibling `.inventory.json` has SHA-256
`591ca79060ada4f248857a749914b8ca4fe541d25331c4a2b74b108a643a4728`.

### Installed readiness qualification

Revision `9ee092d04` passed the diagnostics scenario on AArch64 HVF and
x86-64 TCG with the retained boot-identity kernels. The guest fixtures
seeded a previous boot stamp, removed it with the synchronous preparation
command, and switched the console to graphics mode. The boot probe then
published the running kernel UUID. UID 1000 could read the stamp and was
denied write access, preparation and reads from the private system journal.
The live-root guest refused an installed readiness receipt.

All seven native diagnostic and trial boot test files passed. The sanitized
init policy fixture checked that AArch64 PID 1 waits for preparation before
it starts the probe and graphical manager. The freestanding AArch64 init
linked, the x86-64 startup script passed syntax validation, and a native
package stage installed the boot helper alias and reused its build cache.

The source patch, guest binaries and workspaces, kernels and build logs are
retained in `~/.local/state/vinix/section18-first-frame.n1RxJv`. The verified
sibling `.inventory.json` has SHA-256
`b07af0ffc2f02a3d974c9f9ed21731589d64a6409094c0d687b182e9c1838d1f`.

### Process failure export qualification

Revision `430ab3110` passed `process-diagnostics` on AArch64 HVF and
x86-64 TCG with the retained `14021c7db` kernels. The privileged reader
counted the root fixture's nonzero exit and fatal signal. UID 1000 saw an
empty result before its own failures, then counted exactly its nonzero exit
and SIGKILL through `vinix-admin`. Equal uptime bounds selected just the
signal death. Both commands refused attempts to override the caller's scope.
The guest checked the export against its counts-only JSON schema.

All five native diagnostics and admin CLI test files passed with the regular
build and with AddressSanitizer and UndefinedBehaviorSanitizer. The source
patch, guest binaries, kernels and logs are retained in
`~/.local/state/vinix/section18-failure-export.lLWpdT/proof`. The verified
`proof.inventory.json` beside it has SHA-256
`4c8e763b20e7f384535f295dc7536638f7ac68314527fe358189b5ecaae91195`.

### User crash export qualification

Revision `51bff1bf8` passed `process-diagnostics` and `syscall-policy-crash`
on AArch64 HVF and x86-64 TCG with the retained `14021c7db` kernels. The
fixtures checked exact counts-only JSON under root and UID 1000, equal
uptime bounds, an empty window, and refusal of journal scope overrides.
They counted eligible CPU exceptions and process-killing seccomp verdicts.
All four runs ended in guest-initiated QMP shutdowns.

The four native diagnostics test files and the admin CLI test file passed
both normally and with AddressSanitizer and UndefinedBehaviorSanitizer.
The source patch, input pins, and complete guest workspaces are in
`~/.local/state/vinix/section18-crash-export.PejXnK`. The compressed
workspaces passed restoration against their typed inventory. The verified
sibling `.inventory.json` has SHA-256
`6bbb6033746cbcb8bb78b0c0f156acd84fbaf51f8b79aec4458df93ccc42c4bb`.

### Journal replay qualification

Revision `4f1566d24` passed `diagnostics` on AArch64 HVF and x86-64 TCG
using the retained `14021c7db` kernels. Each guest saw a matching retained
system record followed by a new one through a pipe while the command was
still running. Unmatched events were excluded and UID 1000 was denied
access to the system replay. The ordinary administrative follow command
streamed just the new event from its session.

Six native V test files passed. The eleven manual-free journal checks
included an append during replay, a torn record, and a rotation before the
next live sample. Each complete matching record appeared once.

The guest workspaces, source patch, kernel pins and logs are retained in
`~/.local/state/vinix/section18-journal-replay.iSkFrX/proof`. The verified
`proof.inventory.json` beside it has SHA-256
`30d03cbd340bbc3bc725a3870ca884bac5b3eefc6fa4cf8353195c2d952f0696`.

### Retained journal tail qualification

Revision `c316ea6ef` passed on native AArch64 macOS. The compiled command,
run as an ordinary account, returned the exact two retained records selected
across the rotated and active files. It applied boot, uptime, component and
kind filters before taking the tail, preserved journal order with decreasing
uptime, and denied access to the root-owned system scope.

All 13 native manual-free journal tests and the four diagnostics test files
passed. The journal fixture checked invalid and interrupted rows, limits,
and 100 repeated tail reads under heap accounting.

The executable, source patch, test logs and tool identity are retained in
`~/.local/state/vinix/section18-journal-tail.KoOa0B`. The verified sibling
`.inventory.json` has SHA-256
`18deb1025dfd41e6da10c5686730635c233498b510808c5b195233beaf89affb`.

The x86-64 TCG `diagnostics` scenario passed with the retained `14021c7db`
kernel. It compared the system tail with the final four records from `show`
across both retained files, then verified session filtering and system-scope
refusal as UID 1000. QEMU recorded a guest-initiated shutdown.

The runner used checkout `f4d899948` with the event declarations from
`f324c62f0` and the in-progress `ssh-check` registration. The source hashes,
local patches, generated and linked guest programs, input pins and logs are
in `~/.local/state/vinix/section18-journal-tail-x86.slWbmi`. The verified
sibling `.inventory.json` has SHA-256
`0bbaa1a5533e551e9eac7b9107fa837f445dd37c667c7ea3581a77ab0dbd6885`.

### Administrative journal tail qualification

Revision `fd618d0c2` passed the native administrator CLI test and four
manual-free diagnostics test files. The AArch64 HVF and x86-64 TCG guests
used the retained `14021c7db` kernels. Root's alias matched the last four
system records across both retained files. UID 1000 received its own
session record, and the alias refused out-of-range counts and a scope
override. The administrator help listed `diagnostics tail N`.

Both guests shut down from inside the guest. The x86-64 replay used the
committed Limine provenance helper with a `TMPDIR` containing a space.
The source patches, full guest workspaces, input pins and logs are in
`~/.local/state/vinix/section18-admin-tail-qualification.n07noD`.
The verified sibling `.inventory.json` has SHA-256
`7718f06ca94a66cdfdb7f40e887e71ce8dff27550b0e5ec2d815581fe9054599`.

### Retained boot inventory qualification

Revision `fb8116544` passed all 15 native manual-free journal cases and the
four diagnostics CLI test files. The journal fixture combined interleaved
UUIDs across both files, counted valid untagged rows, and skipped malformed
and interrupted rows. A 100-read heap check matched the parser baseline
with 24 distinct boot IDs in each snapshot.

The `diagnostics` scenario passed on AArch64 HVF and x86-64 TCG using the
retained `14021c7db` kernels. Both guests verified exact system and session
JSON, refusal of system scope for UID 1000 and guest-initiated shutdown.
The final x86-64 run used a 180-second deadline after an earlier 90-second
run timed out before the journal assertions under host load.

The scoped source patch, linked guest workspaces, commands and logs are in
`~/.local/state/vinix/section18-retained-boots.mbMfRH`. The verified sibling
`.inventory.json` has SHA-256
`5577530d5ee9e8db21091e3e2117227420a574355ad1d62349c31691366d554e`.

### Filtered boot inventory qualification

Revision `8aa854028` passed 15 native journal cases, including the repeated
inventory heap check, and all five diagnostics and administration CLI test
files. The journal tests covered filtered tagged and untagged counts across
rotation, combined filters and empty results.

The packaged `diagnostics` scenario passed on AArch64 HVF and x86-64 TCG
with the retained `14021c7db` kernels. Both guests checked exact counts,
the administrative help entry and the matching system and session defaults
for root and UID 1000. They refused a scope override through the alias
and denied an ordinary account's direct system read. Both guests powered
off after the assertions. The compiled diagnostic schema includes the
companion managed SSH check kinds in `concurrent-journal-schema.patch`.

The source patch, compiled guest workspaces, commands and serial and QMP
logs are in `~/.local/state/vinix/section18-filtered-boots.Z0UBgn`. The
verified sibling `.inventory.json` has SHA-256
`56684910bbcb1e41824233150f8d42e59c576ab6339ae6fb0f53dd7f6512b397`.

### Component-filtered export qualification

Revision `47ea30f47` passed six native diagnostics and administration test
files and 15 heap-tracked journal cases. The CLI checks covered missing,
duplicate and invalid component arguments and the help entry.

AArch64 HVF and x86-64 TCG passed the diagnostics scenario with the
retained `14021c7db` kernels. The fixture selected an exact component
alongside kind, boot and inclusive uptime filters, and verified exact
version 1 counts across active and rotated records. UID 1000 exported its
session counts and was refused system scope. The JSON omitted component
names and other private fields, including when the selection was empty.

The source patch, companion journal event schema, kernel pins, guest
workspaces and logs are in `~/.local/state/vinix/section18-component-export.fV3iM1`.
The verified sibling `.inventory.json` has SHA-256
`38e16b92e2801254df08b0c49473b2757bce293f595cde0644bedd830c0c2e89`.

### Recent journal export qualification

Revision `9c09071a6` passed the six native diagnostics and administrator
test files and 15 manual-free journal checks. The heap-tracked fixture
compared 100 bounded exports with 100 tail reads over the same records and
found no additional retained allocations. The functional checks passed with
address and undefined-behavior sanitizers, and the native CLI tail regression
passed.

The diagnostics scenario passed on AArch64 HVF and x86-64 TCG with kernels
from `14021c7db`. Root's export counted across both retained files and applied
filters before its count cap. UID 1000 could export its session and was
refused system scope. The fixture checked exact version 1 count-only output,
discoverability of `export-last N`, and refusal of invalid counts and scope
overrides.

The archive matched the retained workspace, including the source patch,
native test binaries, kernel pins and both guest workspaces. It is
`~/.local/state/vinix/section18-diagnostics-export-last.bksvfP.tar.gz` with
SHA-256 `49a5e9707745e160142bb00527237c003dadbd694a7eb9f858d7e36b9af36dd7`.
