# Pinned SSH health receipts from Vinix guests

Boot the retained Vinix kernel with an isolated, temporary initramfs and
the image's packaged PAM OpenSSH. The test uses public-key authentication
and the same pinned, non-interactive SSH arguments as the workstation
observer. Each probe runs the installed `vinix-admin diagnostics
desktop-health-receipt` command through `vinix-session` and checks its
JSON and exit status.

The fixture creates two ordinary accounts and launches the production
session broker as the desktop owner. A fixture process drives, pauses and
resumes polls over the inherited compositor endpoint. The test checks
absent and starting brokers, live responsiveness, a stalled desktop,
three spaced recovery receipts, and clean shutdown. A second account sees
its own unavailable state during the owner's responsive phase. The broker
rejects private poll requests arriving on its public socket. Every valid
reply matches both a fresh challenge and the guest kernel UUID, which the
runner reads independently over SSH.

The initramfs isolates the real guest transport and broker. The signed
installed-slot fixture supplies separate evidence for ext2 readiness and
firmware promotion.
[Signed slot and promotion checks](../README.md)

Build and run with the same packaged network root and V cross-compilers
as the fleet guest fixtures. Use a kernel with boot UUID support and the
normal QEMU DHCP configuration for each architecture.

```sh
v -prod -cc clang -path '@vlib|@vmodules|.|tests/hardware-platform' \
    -o /tmp/vinix-guest-health tests/installed-health-ssh/vinix-guest/run.v
/tmp/vinix-guest-health aarch64 "$arm_kernel" "$arm_network_root" "$arm_state"
/tmp/vinix-guest-health x86_64 "$x86_kernel" "$x86_network_root" "$x86_state"
```

Each run starts the guest on a disposable QEMU loopback port and uses
temporary Ed25519 test keys. The private workspace retains compiler and
SSH logs, the boot media and the measured recovery cadence.
