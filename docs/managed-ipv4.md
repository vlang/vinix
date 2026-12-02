# Managed IPv4 boot profiles and live changes

Vinix uses DHCP for the active external interface by default. A boot entry can
instead set one static address, its connected subnet, and one on-link default
gateway for `eth0`. The profile applies to the physical adapter that owns the
network stack, including when its link reconnects. IPv6 configuration is
independent.

## Review and use a profile

From the source checkout, run the preflight with the address, prefix, and
gateway supplied by your network administrator.

```sh
v -path '@vlib|@vmodules|kernel' run tools/ipv4-profile 192.0.2.42/24,192.0.2.1
```

The preflight uses the kernel parser. It prints the exact `boot-option`, the
address and prefix, the connected subnet, and the default gateway. A static
profile requires canonical dotted quads and a prefix from `/1` to `/30`. The
address and gateway must be different usable addresses in the same subnet,
which must exclude `127.0.0.0/8`.
Verify the address is reserved for this machine and the gateway is reachable
on the intended network before activating the profile.

If this installation needs name resolution, use the
[managed static DNS procedure](managed-dns.md) while DHCP is running. A static
IPv4 boot leaves existing resolver files in place. The DHCP resolver publisher
and its `vinix.nameservers` fallbacks run only in DHCP mode.

Add the reviewed `vinix.ipv4=192.0.2.42/24,192.0.2.1` option to the `cmdline`
of the intended Vinix boot entry. The change requires write access to the boot
configuration and takes effect at the next boot. Keep a working boot entry
without the option for recovery. To return to DHCP, boot an entry without
`vinix.ipv4` or set `vinix.ipv4=dhcp`. If you applied a managed static DNS
profile, restore managed DHCP DNS separately after a fresh lease arrives.

At boot the kernel records the static address in `/proc/bootlog`. A malformed or
repeated option logs a refusal and leaves `eth0` without an IPv4 address or
route for that boot. The `ip -4 addr show dev eth0` and `ip -4 route show`
commands read the live address and routes through rtnetlink. The default route
is marked `proto static` for a static profile.

## Change the live static gateway

Use the console for this operation if the current remote session routes
through the gateway being replaced. The replacement must be a usable on-link
address in the attached `eth0` static profile. Keep the current gateway from
the review so you can promptly restore routing if the replacement fails.

```sh
vinix-admin network ipv4-gateway
vinix-admin network ipv4-gateway-review 192.0.2.2
vinix-admin network ipv4-gateway-apply FINGERPRINT 192.0.2.2
```

Status and review are available to local accounts in the initial network
namespace. Apply runs through the authentication service with an administrator
password or as root. The service audits the caller and outcome. The kernel
requires the initial user and network namespaces and `CAP_NET_ADMIN`.

The review fingerprint binds the new gateway to the boot, adapter attachment,
MAC, address, subnet, current gateway and revision. Apply compares the live
state again while holding the network stack lock, so an outdated review fails
even if a later change restores the previous gateway. Take a fresh review of
the previous gateway to restore it. The ioctl directly changes the gateway
used for outbound IPv4 traffic. The static address, prefix, and boot profile are
managed separately. The saved boot profile is used again after a reboot or
when the driver attaches another adapter. DHCP connections use the gateway
from their lease.

## Change the live static profile

Review the address, prefix, and gateway together when changing the subnet
or address of the attached static `eth0` interface. Use the local console
or out-of-band management. Changing the active address can close
existing connections, including SSH. Confirm the new address is reserved
and keep the current profile from the review for recovery.

```sh
vinix-admin network ipv4-profile
vinix-admin network ipv4-profile-review 192.0.2.43/25,192.0.2.1
vinix-admin network ipv4-profile-apply FINGERPRINT 192.0.2.43/25,192.0.2.1
```

Status and review are available to local accounts in the initial network
namespace. Apply uses the authenticated administrator action and records
the caller and outcome. The kernel independently requires root in the
initial user and network namespaces with `CAP_NET_ADMIN`. The review
binds the complete proposed profile to the current boot, adapter, and
live revision. Both live commands advance the same revision, so a gateway
change also invalidates an outstanding profile review.

The kernel validates the complete address, contiguous mask and on-link
gateway before changing them together under the network lock. It clears
queued IPv4 neighbor traffic from the earlier configuration when the
address or mask changes. The saved boot configuration, IPv6 and DNS stay
independent. If the new profile is unreachable, recover from the console
by reviewing and applying the known working profile or rebooting. A reboot
or replacement attachment uses the saved boot profile.

## Try a live profile with automatic recovery

Record the fingerprint from a fresh profile review and choose a window
from 5 through 120 seconds. Start the trial through the administrator prompt.
The watchdog starts on the managed machine before applying the change, so
it can restore the previous profile even if the initiating SSH connection
closes. Save the review fingerprint before starting the trial.

```sh
vinix-admin network ipv4-profile-review 192.0.2.43/25,192.0.2.1
vinix-admin network ipv4-profile-trial FINGERPRINT 192.0.2.43/25,192.0.2.1 90
```

Reconnect at the candidate address and check that the management path works.
Run the authorized status command to recover the fingerprint and remaining
time after reconnecting. The output uses tab-separated fields. An active
trial reports `state` as `active`, `remaining-seconds` rounded up to whole
seconds, and its `fingerprint`. A trial displaced by a newer profile reports
`superseded` with no fingerprint. Once the trial ends, status reports
`inactive`. Confirm with a freshly authorized administrator request before
the deadline.

```sh
vinix-admin network ipv4-profile-trial-status
vinix-admin network ipv4-profile-confirm FINGERPRINT
```

Scripts can run `vinix-admin network ipv4-profile-trial-status-json` through
the same audited administrator path. It emits one JSON object with `version`
set to `1` and `state` set to `active`, `superseded`, or `inactive`. Only an
active trial includes `remaining_seconds` and `fingerprint`. The confirmation
and cancellation commands still take that fingerprint in a separate request.

To restore the previous profile before the deadline, run the separately
authorized cancellation command with the same fingerprint.

```sh
vinix-admin network ipv4-profile-cancel FINGERPRINT
```

Cancellation succeeds after the watchdog restores the previous address,
prefix and gateway together. If the SSH connection to the candidate
address closes during restoration, reconnect at the previous address.

Only one trial can run at a time. The watchdog also restores the profile
when the deadline passes without confirmation. Both restoration paths
check the exact applied revision. A later profile or gateway change
supersedes the trial and is preserved. The authentication log records the
initiating, status, confirming and cancelling administrator commands.

The system journal records each completed trial under `ipv4-trial`. The
outcome is `ipv4_trial_confirmed`, `ipv4_trial_cancelled` for an early
restoration, `ipv4_trial_expired` for a successful deadline restoration,
`ipv4_trial_superseded`, or `ipv4_trial_restore_failed`. Outcome records use
zero for PID and detail. They omit addresses, routes and fingerprints.
The supervisor also writes `service_exited` with the wait status for
confirmation (exit 0), restoration (1), supersession (2) or restore failure (3).

```sh
vinix-diagnostics export --system --current-boot --component ipv4-trial \
    --kind ipv4_trial_cancelled
```

Confirmation keeps the profile active for the current attachment. If the
watchdog process is killed, use the local console or reboot into the saved
boot profile. Confirmed and unconfirmed trials use the same attached static
`eth0` scope as regular live profile changes.

## Qualification

```sh
v test kernel/ipv4profile
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/ipv4-profile/run.v \
    --arch aarch64 --kernel /path/to/vinix --state-dir /path/to/empty-state
v -path '@vlib|@vmodules|.|tests/hardware-platform' run tests/accounts/run.v \
    --arch aarch64 --kernel /path/to/vinix --scenario managed-gateway \
    --scenario managed-ipv4-profile --scenario managed-ipv4-trial \
    --scenario managed-ipv4-cancel \
    --state-dir /path/to/new-state
```

Use `--arch x86_64` with its matching kernel. The fixture checks the address,
connected route, gateway, and route origin through rtnetlink. It exchanges
real UDP packets with QEMU's built-in TFTP server at an off-link address for
the static profile. Separate boots exercise implicit DHCP and duplicate-option
refusal. All boots check IPv6 link-local reporting and preservation of the
independently configured static DNS file. The DHCP boot also checks DNS
publication from the lease.

The `cae47fc53` feature patch on kernel base `ea00b700d` passed all three
scenarios on AArch64 HVF and x86-64 TCG, the native parser and preflight
checks, and the host network-options suite under ASan and UBSan. Physical
network qualification remains open.

The checked archive, including both kernels, generated code, and guest
workspaces, is `~/.local/state/vinix/section18-managed-ipv4/managed-ipv4.tar.zst`.
Successful boots used the runner's `--failures-only` media retention setting.
The archive SHA-256 is
`bea6242e1f35a9d661fbde25c3ad5e7bac297e419ff36c3fb2b0cac0e13be9fd`.
Its sibling `managed-ipv4.inventory.json` has SHA-256
`c42d7cd6a670f1d4fc5c43d2722cc1a5a4bc1b72e9527c59c06115bbdbb94c0e`.

### Live gateway qualification

Revision `456ac5bed` passed `managed-gateway` on AArch64 HVF and x86-64 TCG
using production kernels built from the frozen `71ecfec47` source and the
feature patch. The guests applied and restored a gateway through the account
daemon. An off-link TFTP transfer failed through the unresponsive replacement
gateway and recovered after restore. The checks covered stale snapshots, replay,
invalid addresses, ordinary account and isolated network namespace denial,
audit attribution, static DNS, and loopback and link-local IPv6 addresses.

Both architectures passed the `admin` regression and the static, DHCP, and
duplicate-option boot cases. The boot tests checked that live gateway control
requires a static profile. Six native test files passed for the parser, command
dispatch, reviews and authentication. The native macOS system tool also built
and reported that live gateway control requires Vinix.

The source patch, kernels, build logs and guest workspaces are at
`~/.local/state/vinix/section18-live-ipv4-gateway/live-ipv4-gateway.tar.zst`.
Its SHA-256 is `a528fd47351758e9759db71801985fe6c01b24b8cf96f96aba946ce35ede5309`.
The decoded archive matched every path, type, mode, file and link target in
the retained workspace.

### Live static profile qualification

The scoped `e4fb8cbfc` change on `015db9b2e` passed the authenticated
`managed-ipv4-profile` scenario on AArch64 HVF and x86-64 TCG. The guests
changed `10.0.2.6/28,10.0.2.3` to `10.0.2.22/29,10.0.2.18` and restored
the original settings through a fresh review. A UDP socket bound to each
assigned address completed a TFTP transfer. The tests checked kernel
refusal of a malformed mask, stale and cross-command snapshots, ordinary
and isolated callers, and audit attribution through the account daemon.
IPv6 link-local addresses and the static resolver file were preserved.

The independent static boot cases used rtnetlink to verify the new and
restored address, connected route and default gateway. DHCP and malformed
boot profiles refused live updates. The gateway and administrative guest
regressions and all six native test files passed. Physical networking
qualification remains open.

The source patch, production kernels, build logs and guest workspaces
are in
`~/.local/state/vinix/section18-live-ipv4-profile.JQ04oq/live-ipv4-profile.tar.zst`.
The boot-profile cases retained serial logs with `--failures-only`.
Archive SHA-256
`88bf10290297193ae254e4a04b2b40f77b4590e6c35aa2fb220328bfddf07a60`.
The decoded archive matched the retained paths, bytes, modes, types and
link targets.

### Live static IPv4 trial qualification

The scoped `b23c79eac` change on `169976c93` passed the
`managed-ipv4-trial` scenario on AArch64 HVF and x86-64 TCG using the
same pinned kernels as the earlier live static profile test. A candidate
with an unreachable gateway lost TFTP connectivity. After five seconds
without confirmation, the detached watchdog restored the previous address,
prefix, gateway and TFTP connectivity. A reachable candidate stayed active
after a separate administrator command confirmed it. A later gateway change
superseded a third trial and survived expiration.

Both guests rejected overlapping trials, an invalid duration, a wrong or
stale fingerprint, ordinary account confirmation and replay. The tests
checked successful and denied auth audit records, unchanged boot options,
and all three supervisor outcomes in private diagnostics. They used
guest-local administration and real UDP transfers.

The existing `managed-ipv4-profile` scenario passed on both architectures.
Five native V test files passed, and the integrated admin dispatch suite
passed again with the current command table. The native macOS tool built
and refused the Vinix-only operation.

The retained source patch, ELF digests, runner and guest workspaces are in
`~/.local/state/vinix/section18-ipv4-trial.O5QqXN/proof`. The final runs
reused the exact initial guest ELF binaries, rebuilt the guest init fixture
with the direct authorization probe, and used `--failures-only`. The
complete retained workspace passed typed inventory read-back. Its adjacent
`live-ipv4-trial.inventory.json` has SHA-256
`be2060481145a2e752d115a2150ab518076f69ebb431f08df82db4414d44e5e0`.

### IPv4 trial cancellation qualification

Revision `8992b585c` passed `managed-ipv4-cancel` and `managed-ipv4-trial`
on AArch64 HVF and x86-64 TCG with the retained live-profile kernels.
The new fixture verified the exact address, prefix and gateway after
acknowledgement, restored UDP connectivity, and successful and denied
administrator audit records. Both guests refused wrong and stale
fingerprints, malformed packets and a superseded revision. They also
restored the previous profile after a requester disconnected before
reading the acknowledgement. The existing confirmation and timeout
scenarios passed. All four guests powered off through QMP's guest-shutdown
path. Three native test files and the Linux system-tool check passed.

The stock guest links exceeded the 300-second controller limit. The replay
linked the retained generated C at `-O0`, built the changed admin and system
tools with the standard cross-build helper, and used pinned account and
authentication binaries from the earlier trial qualification. It exercised
guest-local administration and real UDP traffic.

The source patch, commands, failed link attempts, executables and guest
logs are in `~/.local/state/vinix/section18-ipv4-cancel.fsXRr5`. The verified
sibling `.inventory.json` has SHA-256
`4ab0bdfdc996a603050260e4556b623fecdcdf5498e9add9174b6e596b089133`.

### IPv4 trial status qualification

Revision `620c1652b` passed the native administrator routing, shipped action
and IPv4 tests. The `managed-ipv4-cancel` and `managed-ipv4-trial` scenarios
passed on AArch64 HVF and x86-64 TCG with the retained live-profile kernels.
Both guests checked the exact active fingerprint, remaining interval,
inactive and superseded states, and direct and authenticated access.
The audit recorded allowed and denied requests without the fingerprint.
Confirmation, cancellation, and deadline restoration passed.

The packaged OpenSSH replay on both architectures reconnected to the trial
address, fetched status and confirmed with its returned fingerprint. It
then queried an inactive state from the restored address after a separate
trial expired. The guest independently checked the two status reads in
the audit under the SSH login UID.

The final account cases rebuilt their guest fixture and reused the same
linked tools as the first runs. Those tools include a concurrent SSH
readiness change. The compiled workspaces, commands, earlier fixture
failures, source patch and SSH transcripts are in
`~/.local/state/vinix/section18-ipv4-trial-status.VmfP9u`. The verified
sibling `.inventory.json` has SHA-256
`903012002554c6e753c7d2b67c672ae4eac0dc6d5bbe391d4111da9f99219c9e`.

### SSH reconnect during a live trial

On AArch64 HVF and x86-64 TCG, host OpenSSH connected to the packaged
OpenSSH server as an ordinary UID account with administrator rights. The
initial session closed on address change. A new session with the pinned
guest host key connected to the candidate address and confirmed the trial.
During a separate unconfirmed trial, a new session reached the candidate
address and another regained the prior address after the watchdog restored
it. Both guests audited two trial starts and one confirmation from UID 1000.
The run covered QEMU user networking on one physical host. Physical network
qualification remains open. [Reproduction and retained evidence](../tests/network/ipv4-trial-ssh/README.md#qualification)

### IPv4 trial JSON status qualification

Revision `d5224212e` passed the `managed-ipv4-cancel` fixture on AArch64 HVF
and x86-64 TCG with the retained live-profile kernels. Both guests checked
active, superseded and inactive status, ordinary-account refusal, and caller
attribution. The final fixture sent a denied run request directly to the
authorization daemon to verify the resulting audit record, alongside the
ordinary CLI refusal. All seven native test files passed. The two IPv4
parser test files also passed with address and undefined-behavior sanitizers.

The production account stager supplied the exact executables for both
packaged OpenSSH runs. On each architecture a host-key-pinned connection
recovered the fingerprint from JSON and confirmed the candidate. A separate
trial expired and the restored address returned the exact inactive JSON
object. The guest attributed both status reads and the confirmation to the
SSH login UID.

The archive matched the complete retained workspaces, including the initial
account runs, final guests, production binaries, input hashes, and SSH
transcripts. It is `~/.local/state/vinix/section18-ipv4-trial-json.UWlJvP.tar.gz`
with SHA-256 `fb4b7e82e5ec6059e92486bb1295240558992ada377b689a509d600d9b7135b0`.
