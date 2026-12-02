# Kernel live patches

Once a kernel with live patch support is booted, a host administrator can
apply and roll back patches without restarting Vinix. Open descriptors and
running processes stay in place. The current patch point, `icmp-echo/v1`,
controls admission of outgoing ICMP echo datagrams. The kernel still checks
the packet type, code, socket capabilities and network namespace through
their ordinary paths.

## Apply and roll back a patch

Read `/proc/sys/kernel/vinix_livepatch` for the supported target, its current
generation and whether a patch and a rollback are available. Each update is
one write containing the target, the expected generation, and either a
program or `rollback`. A successful update advances the generation. A stale
generation fails with `ESTALE` so a concurrent writer cannot overwrite a
change it did not observe.

For example, from an administrator shell on a fresh boot, limit IPv6 echo
datagrams to 512 bytes of data while keeping the ordinary IPv4 limit.

```sh
cat /proc/sys/kernel/vinix_livepatch
printf '%s\n' 'icmp-echo/v1 0 ipv6 not length 520 le or' > /proc/sys/kernel/vinix_livepatch
cat /proc/sys/kernel/vinix_livepatch
printf '%s\n' 'icmp-echo/v1 1 rollback' > /proc/sys/kernel/vinix_livepatch
```

Use the actual generation in each command. Rollback restores the program
that was active immediately before the last successful apply. It is
available once per apply. Changes are scoped to the current boot.

## Compatible patches

`icmp-echo/v1` programs use at most 16 postfix instructions. `length` pushes
the ICMP message length, including its eight-byte header. `ipv6` pushes `1`
for IPv6 and `0` for IPv4. Decimal literals range from `0` to `65535`.
`le`, `eq`, `and` and `or` consume two operands. `not` consumes one. The
program must leave one value. Zero refuses the send with `EPERM` and a nonzero
value continues through the existing send path.

The verifier checks the target version, instruction count and operand stack
before a program is published. A program reads scalar inputs and runs to
completion at one call site. This interface covers changes expressible at its
versioned hooks. A new native kernel build, a new hook, driver changes, and
kernel data-layout changes take effect on boot. The packaged desktop can be
updated independently with `vinix-desktop-reload BINARY`.

## Verification

```sh
v test kernel/livepatch/format
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/livepatch/run.v \
  --arch aarch64 --kernel /path/to/arm64/vinix
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/livepatch/run.v \
  --arch x86_64 --kernel /path/to/amd64/vinix
```

The QEMU test checks a single boot identity, keeps IPv4 and IPv6 sockets
open across changes, and exercises apply, replacement and rollback. It also
checks rejection of malformed programs, a stale generation and a write from
an ordinary process using an inherited descriptor.

The AArch64 and x86-64 QEMU checks passed on kernels built from `745e38a7f`
with the live patch changes. The retained test bundle is
`~/.local/state/vinix/livepatch.8A7OsQ`. Its `SHA256SUMS` digest is
`a715484c3075e1b2c499f7819bb55692e115d7758edb2162e94783ad4de61b77`.
