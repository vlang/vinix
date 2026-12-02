# Installed desktop health over pinned SSH

The runner starts an unprivileged OpenSSH daemon on a temporary loopback
port. Its forced command returns controlled health receipts carrying the
boot UUID from the signed fixture's actual candidate readiness receipt.
The workstation runs the production observer against the retained signed
cache. A disposable agent and keys provide public-key authentication.

The fixture checks three distinct challenges at the required cadence.
It rejects a stalled sample, replay, different boot UUID, timeout,
oversized output, exit-status mismatch, invalid host key, and a stale
update approval. The wrong key and stale approval each yield zero
remote command invocations.

Build the workstation tool and runner with V and run them with the
signed and healthy trial workspaces from the
[alternate slot fixture](../iso-alternate-install/README.md#supervised-live-desktop-trial).
Use an ordinary account that can log into an unprivileged local OpenSSH
daemon with an ephemeral authorized key.

```sh
v -prod -cc clang -path '@vlib|@vmodules|.|tools/accounts' \
    -o /tmp/vinix-system-update tools/system-update
v -prod -cc clang -path '@vlib|@vmodules|.|tests/hardware-platform' \
    -o /tmp/vinix-installed-health-ssh tests/installed-health-ssh/run.v
/tmp/vinix-installed-health-ssh /tmp/vinix-system-update \
    "$signed_slot_workspace" "$healthy_trial_workspace" "$new_state_dir"
```
