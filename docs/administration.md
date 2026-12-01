# Administer Vinix from a terminal

Run `vinix-admin help` for the administrative commands and `vinix-admin help GROUP`
for the arguments in one group. The same commands work from a local shell or a
shell opened through [OpenSSH](../README.md#incoming-ssh-connections). In an SSH
session, use `ssh -t` when a command needs an interactive password prompt.

| Group | Commands | Access |
| --- | --- | --- |
| `services` | `list` returns the caller's desktop session services | Running desktop session for the calling UID |
| `users` | `list`, `check`, `add`, `remove`, `rename`, `password`, `lock`, `admin` | Administrator password or root through `vinix-authd` |
| `storage` | `mounts`, `status DEVICE`, `health DEVICE` | Mount table and existing `vinix-volume` device permissions |
| `network` | `status` reads interface traffic counters. `hostname NAME` changes and saves the hostname. `hosts` and `hosts-review-*` inspect local resolver mappings. `hosts-apply-*` apply reviewed edits | Counter and mapping reads are public. Changes require an administrator password or root |
| `updates` | `status` shows the installed image and any cached release notice. `list`, `review-upgrade`, `apply-upgrade FINGERPRINT` manage application updates | Package service read permissions. Applying a reviewed change requires an administrator password or root |
| `policy` | `show`, `review FILE`, `apply FINGERPRINT FILE` manage application policy | Package service read permissions. Applying a reviewed change requires an administrator password or root |
| `diagnostics` | `show`, `export` inspect logs on images with `vinix-diagnostics` | Own session for ordinary users, system log for root |

`services list` returns the broker's `vinix-service-status` version 1 format.
After the header, each tab-delimited row contains `service`, index, name,
state, PID, exit status, enabled flag and failure count. State values 0 through
5 correspond to stopped, starting, running, stopping, backoff and failed.
Use the desktop service controls to change a session service. System daemon
lifecycle remains with its existing boot or launch mechanism.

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
security event stream. `users add` and `users password` prompt separately for the
new account's password. `users remove` preserves the home directory. Running the
CLI never grants access beyond the underlying tool. The authentication client
checks the server's root peer credentials before sending a request.
[Accounts and privilege boundaries](accounts.md), [managed host mappings](managed-hosts.md).
