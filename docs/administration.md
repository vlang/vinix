# Administer Vinix from a terminal

Run `vinix-admin help` for the administrative commands and `vinix-admin help GROUP`
for the arguments in one group. The same commands work from a local shell or a
shell opened through [OpenSSH](../README.md#incoming-ssh-connections). In an SSH
session, use `ssh -t` when a command needs an interactive password prompt.

| Group | Commands | Access |
| --- | --- | --- |
| `services` | `list`, `status`, `logs NAME LINES`, `start NAME`, `stop NAME`, `enable NAME`, `disable NAME` | Running desktop session for the calling UID. Changes require the ordinary account's own password |
| `services` | `ssh-status`, `ssh-status-json`, `ssh-start`, `ssh-stop`, `ssh-reload`, `ssh-enable`, `ssh-disable` manage the packaged OpenSSH listener and boot startup | Administrator password or root through `vinix-authd` |
| `services` | `ssh-check` validates the packaged OpenSSH configuration and host keys | Administrator password or root through `vinix-authd` |
| `services` | `audit-status`, `audit-status-json` show the background collector's state and progress. `audit-flush` saves the current kernel security snapshot | Administrator password or root through `vinix-authd` |
| `users` | `list`, `check`, `add`, `remove`, `rename`, `password`, `lock`, `admin` | Administrator password or root through `vinix-authd` |
| `storage` | `mounts`, `status DEVICE`, `health DEVICE`, and reviewed mapping creation, growth and removal | Read access follows the device permissions. Applying a reviewed change requires an administrator password or root |
| `network` | `status` reads interface traffic counters. `interfaces` lists current links and addresses. `routes` groups published routes by output interface. `hostname NAME` changes and saves the hostname. `hosts` manages local mappings. `dns` shows the active resolver profile. The `hosts-*` and `dns-*` commands review and apply changes | Counter, interface, route, mapping and profile reads are public. Changes require an administrator password or root |
| `updates` | `status` shows the installed image and any cached release notice. `status-json` reports the release tags, channels and their comparison for scripts | Read access to the release marker and cached notice |
| `updates` | `list`, `review-upgrade`, `apply-upgrade FINGERPRINT` manage application updates | Package service read permissions. Applying a reviewed change requires an administrator password or root |
| `updates` | `trial-receipt CHALLENGE` records the release and selected file digests from a [live trial boot](system-update-review.md#verify-the-live-trial-boot) | Read access to the trial guest's RAM root |
| `policy` | `show`, `review FILE`, `apply FINGERPRINT FILE` manage application policy | Package service read permissions. Applying a reviewed change requires an administrator password or root |
| `diagnostics` | `show`, `tail N` and `follow SECONDS` read logs. `export` and `export-last N` report counts by event type. `boots` lists retained boot IDs and record counts. `desktop-health` checks the caller's desktop event loop, and `desktop-health-receipt CHALLENGE` binds the check to a boot. `inspect PID`, `observe PID SECONDS`, `stack PID`, `failures` and `crashes` read process snapshots, observations, user stacks and retained failures | Own session logs and desktop health for ordinary users, system logs for root, and kernel process-inspection permissions for process reports |

`vinix-admin services status` shows service names, process state, PID, and both
the configured and current requests to run. Use `start NAME` or `stop NAME` to
change the current request for the lifetime of the broker. Use `enable NAME` or
`disable NAME` to apply the request now and save it for later sessions. The
supervisor starts providers before their dependents and stops dependents first.
After a successful command, the process state can take time to change. A service
with `REQUESTED` set to `1` waits for its dependencies when they are down.

Lifecycle commands authenticate through `vinix-authd`, which records the
operation, calling account, and result in its audit log. The broker receives only
a named operation for an existing user service. The desktop remains responsible
for importing or removing service definitions.

`services list` retains the broker's `vinix-service-status` version 1 format.
After the header, each tab-delimited row contains `service`, index, hex-encoded
name, state, PID, exit status, configured enable flag and failure count. State
values 0 through 5 correspond to stopped, starting, running, stopping, backoff
and failed.

Use `vinix-admin services logs NAME LINES` to read recent standard output and
errors for a service registered in your running desktop session. Request
1 to 200 lines. The broker reads at most 16 KiB from the private service
log and marks output cropped by the byte limit. The command displays
printable ASCII, tabs and newlines directly, with other bytes shown as
`\xNN`. A stopped service can still have retained output. Read the logs
under the same account, including when connecting over SSH.

Run `ssh-keygen -A` as root once to prepare host keys. Use
`vinix-admin services ssh-check` to validate the current files before
starting or reloading OpenSSH. The read-only check works with the listener
stopped or active. It uses a five-second deadline and prints a fixed result.
The authorization service records the caller and exit status. To review
checks that failed, run the following command as root.

```sh
vinix-diagnostics tail 20 --system --component sshd --kind service_check_failed
```

Use `vinix-admin services ssh-start` to start the managed listener on the addresses
and ports in `/etc/ssh/sshd_config`. Start checks the configuration and host keys
before launching and reports success after OpenSSH opens its listener sockets
and signals readiness. `ssh-status` reports whether the managed process is
running.

`vinix-admin services ssh-status-json` emits one version 1 JSON object.
`running` is true when the supervisor confirms its listener process is
running. `boot_profile_present` is true when the private saved boot profile
is present with the expected ownership, permissions and size. The two
fields describe independent observations. A stopped listener can have a
saved profile. The command uses the same audited administrator authorization
as `ssh-status`. If the profile is unsafe or the supervisor control request
fails, the command returns a diagnostic and a nonzero exit code.

`ssh-stop` stops that listener, so new connections cannot use it. OpenSSH's
per-connection processes handle established sessions. After editing the OpenSSH
configuration, run `vinix-admin services ssh-reload`. The supervisor checks the
configuration and host keys before signaling its own listener. Established
sessions continue while OpenSSH reexecutes the listener under the same PID.
The command acknowledges delivery of the signal. Check the listener status and
test a new connection after changing listening addresses or authentication rules.
To start automatically on a desktop boot, generate host keys, configure SSH,
and run `vinix-admin services ssh-enable` once. It checks the configuration
and saves `sshd_config`, its standard drop-ins and the standard host keys in
the private `/root/.vinix-ssh.json` profile. A persistent `/root` or an
installed system disk is required. At boot, the graphical manager restores
the profile and starts OpenSSH after `vinix-authd` is ready. The saved
`PasswordAuthentication` setting and host key fingerprints carry over.
Run `ssh-enable` again to save later changes. Use `ssh-disable` to remove the
saved profile and disable boot startup, and `ssh-stop` to stop the listener
in the current boot.

The saved configuration supports the packaged `sshd_config.d/*.conf` include.
Files outside the profile, such as users' `authorized_keys`, use their normal
storage. On a headless boot with a ready authentication service, root can run
`/usr/sbin/vinix-system ssh boot` to restore the saved profile and start it.

Lifecycle commands target the supervisor's own child. The daemon uses its
standard syslog facility. The supervisor records managed listener starts,
failures, exits, forced stops, and reload outcomes in the root system journal.
[OpenSSH daemon options](https://man.openbsd.org/sshd), [system diagnostics](system-diagnostics.md)

Use `vinix-admin services audit-status` to see whether the background collector
is running and compare the kernel's security event sequence with the private log.
`audit-flush` saves the latest retained events and writes an explicit gap for
sequences that rolled out of the kernel ring before collection. Both commands
print counts, the boot ID, and the log's last covered sequence. The authentication
service records the caller and outcome. [Security event collection](../tools/security-events/README.md#the-collector)

Use `vinix-admin services audit-status-json` for a versioned JSON result from
the same read-only operation. It reports whether the collector holds its
private lock and how many sequences remain beyond the log watermark in the
current boot. [JSON fields](../tools/security-events/README.md#json-status)

`vinix-admin storage review-map DEVICE SLOT OFFSET_BYTES LENGTH_BYTES ro|rw`
shows a proposed live mapping and prints its fingerprint. Use `storage apply-map`
with the same arguments followed by that fingerprint. The action opens the disk
again, verifies its identity and geometry, and passes that same open disk to the
kernel. The authentication service records the calling account and outcome.
[Reviewed logical volume creation](storage-volumes.md#reviewed-logical-volume-creation)

Use `storage review-grow DEVICE LENGTH_BYTES` or `storage review-remove DEVICE`
for a live `/dev/mapper/vinixN` mapping. Follow the matching `storage apply-grow`
or `storage apply-remove` arguments with the review fingerprint. These named
actions also record the calling account and outcome.
[Reviewed logical volume growth and removal](storage-volumes.md#reviewed-logical-volume-growth-and-removal)

`vinix-admin network interfaces` reports the current links and addresses
as JSON, including links that have yet to acquire an IPv4 address.
Use `vinix-admin network routes` to see the published routes and gateways
grouped by interface.
[Network interface inventory](network-interface-inventory.md)

Use `vinix-admin network ipv4-profile-trial-status` or the versioned
`ipv4-profile-trial-status-json` after reconnecting to recover an active
static IPv4 trial's fingerprint and remaining seconds.
Use `vinix-admin network ipv4-profile-cancel FINGERPRINT` with that
fingerprint to restore the previous profile before the deadline. These commands
require administrator authorization and record the caller and
result in the authentication audit log.
[Managed IPv4 trial](managed-ipv4.md#try-a-live-profile-with-automatic-recovery)

`vinix-admin diagnostics inspect PID` prints one JSON snapshot of the process.
Use `vinix-diagnostics inspect PID --thread TID` to inspect a specific thread.
`vinix-admin diagnostics stack PID` prints a private user-stack sample.
Use `vinix-diagnostics stack PID --thread TID` to sample a specific thread.
`vinix-admin diagnostics failures` lists recent signal deaths and nonzero exits.
`vinix-admin diagnostics export-failures` exports shareable counts from the
same caller-scoped exit records.
`vinix-admin diagnostics crashes` reads retained user stacks for fatal CPU faults.
`vinix-admin diagnostics export-crashes` summarizes retained crash samples by
signal using the same caller-scoped permissions.
[Process and thread diagnostics](system-diagnostics.md#inspect-a-process-or-thread)

Run `vinix-admin diagnostics desktop-health` as the account that owns the
desktop session, locally or over an authenticated SSH connection. The version
1 JSON result contains a `state` field. The command exits successfully for
`responsive`, when the session broker received a desktop event-loop poll less
than five seconds ago through their private inherited connection.
`starting` covers the first five seconds before the first poll. `stalled`
means the broker is reachable and the poll deadline elapsed. `unavailable`
covers an absent, shutting down, unresponsive or older broker. These three
states exit with status 1. Output is limited to the schema version and state.

Use `vinix-admin diagnostics desktop-health-receipt CHALLENGE` as the same
account to include the current kernel boot UUID and a workstation-generated
challenge in a versioned receipt. The command reports the same four states
and exit statuses. A malformed challenge or unavailable boot UUID exits
with status 2 and prints the error to standard error.
[Verify live health on the installed slot](system-update-review.md#verify-live-health-on-the-installed-slot)

For package upgrades, read the output of `vinix-admin updates review-upgrade`,
then pass its fingerprint to `vinix-admin updates apply-upgrade`. Review a
policy document using `vinix-admin policy review /path/to/policy.json`, then
pass its fingerprint and the document to `vinix-admin policy apply`. The
package service checks the fingerprint against current state again before
committing. System image upgrades follow the release and installation workflow.
[Package administration and policy](application-distribution.md).

Account and hostname operations use named `vinix-authd` actions. The daemon
authenticates the kernel-reported caller and validates arguments. It records
the outcome of submitted actions in `/var/log/vinix/auth.log` and the kernel
security event stream. The current file and `auth.log.1` live in a private
root-owned directory and hold up to 256 KiB each. On the first write to an
oversized older log, the daemon keeps the newest complete lines that fit in
the previous file. Kernel audit
reporting continues if the log file is unavailable. `users add` and
`users password` prompt separately for the new account's password.
`users remove` preserves the home directory. Running the
CLI never grants access beyond the underlying tool. The authentication client
checks the server's root peer credentials before sending a request.
[Accounts and privilege boundaries](accounts.md), [managed host mappings](managed-hosts.md), [managed DNS profiles](managed-dns.md).
