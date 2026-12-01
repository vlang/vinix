# System diagnostics

Vinix desktop images install `vinix-diagnostics`. The command reads the
system journal for root and the current user's session journal for ordinary
accounts. Root can select its own session journal with `--session`.

```sh
vinix-diagnostics show
vinix-diagnostics export > diagnostics.json
vinix-diagnostics show --system
vinix-diagnostics show --session
```

`show` displays schema version 1 JSON Lines records, in journal order. Each
record carries an event type, component identifier, Unix time, monotonic
uptime in milliseconds, and any applicable process ID and numeric detail.
For a signal death, the detail is the signal number. For an unsuccessful
ordinary exit, it is the exit code. `service_exited` gives the wait status
as seen by the supervisor. A `service_started` record means that its
guardian was spawned, and a `service_stop_timeout` means that supervision
escalated from termination to killing its process group.

Root's `/var/log/vinix-diagnostics` records the start of desktop boot,
graphical manager startup failures and abnormal greeter/compositor exits.
The boot helper observes the console entering graphics mode. It reports
a missing first frame at 45 and 90 seconds while the console is observable
and records a probe failure if the console does not supply a mode. The
existing ARM watchdog can still request a kernel thread dump on the console.
An account's `$HOME/.vinix-diagnostics` records lifecycle events for the
services managed by its session broker.

Each scope keeps at most two 256 KiB journal files. The directories are
mode `0700` and the files are mode `0600`, with owner and link checks on
open. Interrupted records are skipped. A read uses a bounded snapshot of
both files. The journal survives boots when its backing filesystem does.
If the directory, file, or lock is unavailable, the producer reports the
failure locally and continues.

`export` emits only a schema version and aggregate counts by event type for
the selected scope. The output contains no times, identifiers, paths, exit
codes or process IDs. Kernel messages, command arguments, environment
variables, application stdout and credentials are outside the journal schema.
The reports cover desktop boot and supervised services. General application
hang detection, stack traces and core dumps require separate diagnostics.

## Verification

Run the journal's native tests and the desktop service integration suite.

```sh
v -cc clang -gc none -manualfree -d track_heap -stats \
  -o /tmp/vinix-diagnostics-test desktop/diagnosticlog/store_test.v
v -nocache run desktop/tools/test-services.v
```

The QEMU fixture exercises the production CLI and boot helper alias against
the real kernel. It verifies first-frame detection using the console graphics
mode transition, checks the ordinary user's access boundaries, and confirms
that local reports and export preserve their respective scopes.

```sh
v -nocache -path '@vlib|@vmodules|tests/hardware-platform' \
  run tests/diagnostics/run.v --arch aarch64 --kernel /path/to/kernel
```

Use `--arch x86_64` and an x86_64 kernel for the same scenario on amd64.
The controller uses the [hardware test compiler and emulator options](../tests/hardware-platform/README.md).

The native journal tests passed on 2026-12-01, including zero retained
bytes across 100 repeated reports. The desktop service integration suite
recorded a real supervised process death. The QEMU scenario passed on
both architectures with the guest programs built from this change. The
kernel inputs, media, serial receipts and `SHA256SUMS` are under
`~/.local/state/vinix/section18-diagnostics-arm64` and
`~/.local/state/vinix/section18-diagnostics-amd64`.
