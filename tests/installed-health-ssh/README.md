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

The same runner checks the SSH-only observation path using the retained
first-frame evidence in its forced command. It returns one pending result
before the valid receipt and can also keep readiness pending or substitute
an older boot UUID or different installed measurement. The managed path
uses a private trial ticket with the same pinned loopback endpoint.

Build the workstation tool and runner with V and run them with the
signed and healthy trial workspaces. Use an ordinary account that can
log into an unprivileged local OpenSSH daemon with an ephemeral key.
[Alternate slot fixture](../iso-alternate-install/README.md#supervised-live-desktop-trial)

```sh
v -prod -cc clang -path '@vlib|@vmodules|.|tools/accounts' \
    -o /tmp/vinix-system-update tools/system-update
v -prod -cc clang -path '@vlib|@vmodules|.|tests/hardware-platform' \
    -o /tmp/vinix-installed-health-ssh tests/installed-health-ssh/run.v
/tmp/vinix-installed-health-ssh /tmp/vinix-system-update \
    "$signed_slot_workspace" "$healthy_trial_workspace" "$new_state_dir"
```

Pass a fifth argument with the current `vinix-uefi-boot-once` executable
to test health-gated staging and selection. The runner compares the
promoted file to a separately staged offline file. It injects stalls,
changed firmware bytes and a concurrent template selection after sampling
begins. It also checks early refusal for stale approvals and a pending
one-shot selection.

```sh
v -cc clang -o /tmp/vinix-uefi-boot-once tools/uefi-boot-once
/tmp/vinix-installed-health-ssh /tmp/vinix-system-update \
    "$signed_slot_workspace" "$healthy_trial_workspace" "$new_state_dir" \
    /tmp/vinix-uefi-boot-once
```

Then use the alternate-slot runner's `--boot-health-staged` mode to boot
the exact staged bytes twice from a writable copy and verify fresh
first-frame receipts against the signed image and expected EFI slot.

```sh
/tmp/vinix-slot-test --boot-health-staged /tmp/vinix-system-update \
    "$signed_slot_workspace" "$healthy_trial_workspace" \
    "$new_state_dir/promote.stdout" "$cold_boot_state_dir"
```

Use `$new_state_dir/selected-cold-boot.json` in place of `promote.stdout`
to boot the working copy prepared by the combined health and selection
workflow.

Pass the compiled OVMF tool after the state directory to exercise the
template selector. The runner selects the retained original, switches to
the promoted template and boots its prepared working copy twice. Then it
restores the archived original, prepares another copy and verifies a fresh
signed receipt from the original slot.

```sh
/tmp/vinix-slot-test --boot-health-staged /tmp/vinix-system-update \
    "$signed_slot_workspace" "$healthy_trial_workspace" \
    "$new_state_dir/promote.stdout" "$new_cold_boot_state_dir" \
    /tmp/vinix-uefi-boot-once
```

## Qualification

Revision `d58a1e242` passed the native update reviewer tests and two runs
with OpenSSH 10.5p1 on macOS. The second run used independent copies of the
verified candidate cache and QEMU readiness receipts. It checked the full
observation and each error through the production command.

The retained inputs, binaries, source patch, SSH transcript and verdicts
are in `~/.local/state/vinix/section18-ssh-health.3T535F`. The independently
verified sibling inventory has SHA-256
`9183f13f32bf62afe035c7b4da9dbd7621163a6d1762471ceb8551bff26b4515`.

### Health-gated promotion qualification

Revision `be7b9943e` passed the native firmware parser, system update and
live fixture tests. The current and prior offline CLIs produced identical
one-shot and promotion reviews for the retained input. The loopback
OpenSSH fixture supplied controlled replies and staged a private VARS file
matching the prior offline tool byte for byte. Pending `BootNext` and a
stale approval failed before SSH. A stall and a firmware change during
sampling each left the output path absent.

The staged SHA-256 was
`717ff8c93094345a9bb64b45dbc8821ec28aa5dbff54bfdeaaf96d0afc5942d0`.
The x86-64 QEMU cold-boot runner verified two fresh first-frame receipts
from the candidate using a working VARS copy and a disposable disk
overlay. The staged image and retained backing disk kept their original
digests.

The source revision, tested tools, input pins, OpenSSH logs and cold boot
evidence are in `~/.local/state/vinix/section18-health-promotion.ZSxS6w`.
The verified sibling inventory has SHA-256
`5654b2a18bb1f02bd4e45569607c384e7746046bddec3dcab50206274c062059`.
The backing disk and signed cache remain in the pinned prior workspace at
`~/.local/state/vinix/section18-installed-health.f8DEBY`.

### Template selection and recovery qualification

Revision `5ae0fafed` passed the native OVMF and update tests. The selector
refused stale digests, unsafe selector targets, a locked directory and a
modified template. The working-copy command refused an existing output
path. The loopback health promotion replay produced the same promoted
bytes as the earlier qualified run.

The x86-64 TCG fixture seeded the original, selected the promoted digest,
and booted its writable copy twice. It restored the original selection,
prepared a fresh copy, and booted the original slot. Each boot returned a
new UUID and passed signed readiness verification. Both retained
templates and the signed backing disk matched their input digests.

The source patch, tool pins, boot transcripts and selector states are in
`~/.local/state/vinix/section18-ovmf-template.JgyowT`. The verified sibling
inventory has SHA-256
`d8c32dca1c360e5901ea84914a4e2d66259fcbd4c633114e2fe488861787fbda`.
The signed backing disk and promotion receipt remain in the prior
workspaces named by the retained input pins.

### Combined health and template qualification

Revision `ac155bf61` passed the native OVMF and system update tests.
The loopback OpenSSH runner used retained signed readiness evidence and
controlled broker replies. It accepted three healthy samples, rejected
a stall, and preserved a competing template selection made during the
last sample. A stale selector approval failed before SSH.

The accepted selection prepared a writable image matching the earlier
offline promotion byte for byte. Two x86-64 TCG cold boots from those
bytes selected the candidate and returned fresh verified first-frame
receipts. The retained signed disk and the prepared input kept their
digests.

The tested tools, input pins, SSH transcript, selector states and QEMU
logs are in `~/.local/state/vinix/section18-health-selection.S2FTYm`.
The verified sibling inventory has SHA-256
`85c89c4ffb3092f412acb303c98ec9fc23315f0311c4fb35380cf0e28904bf96`.

### SSH-only readiness and health qualification

Revision `31a1f4b0c` passed four native V test files and the loopback
OpenSSH runner with the retained signed x86-64 cache and first-frame
receipts from `section18-installed-health.f8DEBY`. The standalone command
retried one pending result with the same challenge, verified the receipt,
and collected three fresh responsive samples from the verified boot.

The runner checked expiry, wrong challenge and slot, altered installed
measurement, the previous boot UUID, and a boot change before the first
health sample. An invalid release approval or host pin produced zero
remote readiness calls. The managed command also retried readiness over
the same loopback connection and published a confirmation for the exact
active ticket. The server supplied controlled replies over real OpenSSH.

The source patch, binaries, retained input pins and transcripts are in
`~/.local/state/vinix/section18-ssh-only-health.Th2vHo/proof`. The verified
`proof.inventory.json` beside it has SHA-256
`dc67a6b104316c765e9f915527071cd62d56c03d732bd218069680e716a74fb7`.
