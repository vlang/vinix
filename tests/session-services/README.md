# Standalone desktop services

Run the host checks with:

```sh
V=/path/to/v v run desktop/tools/test-services.v
```

They build the actual `vinix-session`, `vinix-timesync` and
`vinix-service-runner` executables, then check authenticated IPC, legacy clock
configuration migration, durable alarms, clipboard revocation, service
dependency restarts and process-group cleanup after a broker crash. The idle
request and queue tests also check retained allocations with `-d track_heap`.
Compositor controls require a private inherited connection. Tests reject public
attachment with identical PID/UID credentials and check exec isolation, loss of
the connection, fresh-connection recovery and the real compositor startup wrapper.

`guest.v` is the PID 1 fixture for ARM64 and x86-64 QEMU boots. Its initramfs
needs the three matching static helpers in `/usr/bin`, built by
`desktop/tools/build-services.v`. No external network is needed. It verifies
each process's real `/proc` command line, the clock worker's ancestry,
graceful shutdown and cleanup after a killed broker. Including the newly built
`/usr/bin/vinix-desktop` also checks that the old `--session-services` command
execs `vinix-session` without opening a display. On x86-64, verdicts go to
`/dev/com1`. A successful boot prints `SESSION SERVICES PASS`.

The fixture also blocks the private service log directory to exercise actual
spawn failure. It checks two scheduled backoffs, budget exhaustion, and the
aggregate export without service names. Boot with the production helpers from
the matching architecture.

The desktop health check uses the production `vinix-session --desktop-health`
command against the guest's live broker. It exercises startup, the real
five-second polling deadline, recovery and loss of the broker. The fixture
drives the inherited control connection with the same `take` request as the
compositor event loop. It also exercises the boot-bound receipt for each
state, comparing the response to the expected challenge and current kernel
boot UUID. The fixture verifies read-only runtime-directory lookup when
no broker exists.

The service log check launches `vinix-admin services logs` as UID 1000,
using the real broker and service runner. It reads the tail written by the
test service, checks terminal escape rendering and rejects permissive
file modes or a removed service. The unset broker case checks that a
read leaves the runtime path absent. Host tests exercise the byte cap,
symbolic and hard links, selector checks and retained allocations.

```sh
VINIX_SESSION_GUEST_BIN_DIR=/path/to/built/services \
    v -path '@vlib|@vmodules|tests/hardware-platform' run tests/session-services/run.v \
    --arch aarch64 --kernel /path/to/vinix --state-dir /path/to/new-state
```

The macOS desktop capture at `docs/screenshots/vinix-desktop-recreated.png`
uses the split executables and shows the real process list.

## Restart budget qualification

The scoped `9d3390b2c` change on `169976c93` passed the native session
policy and journal suites, plus the standalone broker integration and heap
checks. The policy test simulated a first spawn failure after two minutes of
uptime. Three failed attempts exhausted a two-retry budget. A separate case
confirmed that a service which runs for a minute recovers its budget.

Production static services passed on AArch64 and x86-64 QEMU with the
retained `e4fb8cbfc` kernels. The broker hit the actual launcher's failure
path, logged backoffs of 100 and 200 ms and exhausted the budget on the third
attempt. The obstruction stayed intact, and aggregate export omitted the
service name. The normal clock service shutdown and crash cleanup also passed.

The scoped patch, guest build and console logs, kernels and staged binaries
are in `~/.local/state/vinix/section18-service-restarts/service-restarts.tar.zst`.
The guest runner used `--failures-only` for generated media retention.
The decoded archive matched the original bytes, paths, modes, types and links.
Its SHA-256 is
`289d2217790d74afa6095a39223659147d2e55d85d9a02e09b24cf9d1662af5d`.

## Desktop health qualification

Revision `eb7ed05a6` passed the standalone services fixture with the
production `vinix-session` binary on AArch64 HVF and x86-64 TCG. Both
guests checked the JSON and exit status for startup, polling, an elapsed
five-second deadline, recovery and shutdown. The native headless session
fixture checked that the compositor's real event-loop service poll changes
the status from `starting` to `responsive`. The native service suite,
including the request allocation check, and the administration dispatch
and selector tests also passed.

The source revision, tool and kernel pins, tested binaries, boot media and
logs are in `~/.local/state/vinix/section18-desktop-health-20261202`. The
verified sibling `.inventory.json` has SHA-256
`9be13e636d13297089d2eacc5fa81ccef07726d1aa8233bc33ab2ac002fc13af`.

## Boot-bound desktop health receipt qualification

Revision `c8562e3cf` passed the native administration dispatch and update
verifier tests. The verifier rejected stale or reused challenges, a
different boot UUID and every nonresponsive state. The standalone session
binary rejected a malformed challenge before printing a receipt.

The AArch64 HVF and x86-64 TCG guests checked receipt fields and exit
statuses with the production session helper. The check covered absent and
starting brokers, responsive and stalled polling, recovery and shutdown.

The signed x86-64 installation fixture collected three spaced samples
through the production admin and session binaries under UID 1000. The
workstation verified the final responsive sample alongside the candidate's
signed installed measurement and first-frame receipt. Pausing the fixture's
private compositor polls produced a stall. After one QMP reset, the
original slot supplied a new boot UUID and a verified responsive receipt.
[Supervised live desktop fixture](../iso-alternate-install/README.md#supervised-live-desktop-trial)

The retained workspace `~/.local/state/vinix/section18-installed-health.f8DEBY`
contains the source patch and revision, binary and kernel pins, service
guests, the signed test images, original disks, firmware and serial
transcripts. Its sibling `section18-installed-health.f8DEBY.inventory.json`
has SHA-256
`41f6d9ba4633b1be673b37a6c5ebee2df1d8a150febc47f4c3026e510c8af480`.

## Private service log qualification

Revision `febe9ca0e` passed the native service, selector, admin dispatch
and heap tests. One hundred log tail requests retained zero bytes. The
native checks also covered byte-limited output, partially written lines,
foreign peer credentials, symbolic links and hard links.

The AArch64 HVF and x86-64 TCG guests used production static service
binaries and the production admin CLI. As UID 1000, each guest read the
expected escaped tail from an actual service, refused a permissive file
mode and rejected the service after removal while its log remained on
disk. The absent-broker check verified read-only runtime lookup.

The binaries, source revision and patch, kernel pins and console logs
are in `~/.local/state/vinix/svc-logs.sEBn2d`. The verified sibling
inventory has SHA-256
`f2022b520b3fc10ad9c964713fbab63e92c79b5221dad90b6947dfb05642982e`.
