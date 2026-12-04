# Single-vector PCI MSI transactions

This portable V core programs the conventional PCI MSI capability used by
Linux Ethernet drivers, including e1000e. It covers 32-bit and 64-bit message
addresses, optional per-vector masking, single-message selection, and cleanup
after configuration transport failures. It performs actual register operations
through the supplied callbacks. It allocates no dynamic state.

The register layout and single-message programming order are based on the
pinned Linux 6.6.157 sources:

- `include/uapi/linux/pci_regs.h`
- `drivers/pci/msi/msi.c`
- [Linux MSI driver guide](https://www.kernel.org/doc/html/v6.6/PCI/msi-howto.html)

## Ownership and native integration

The owner supplies a conventional-capability offset obtained from a validated
PCI capability chain. It exclusively owns the PCI function, has checked that
MSI-X is disabled, and serializes all accesses to this transaction and the
device's MSI configuration. A live transaction must not be copied. Its saved
I/O callbacks and context must remain valid through cleanup.

1. Allocate a native interrupt vector and install its dispatcher.
2. Call `prepare` with the device callbacks, MSI capability offset and native
   interrupt message. MSI remains disabled. Vector zero is masked if supported.
3. Publish the driver handler and call `enable`.
4. Before teardown, stop the device's interrupt-producing work, call `disable`,
   synchronize the native interrupt, and then call `restore`.
5. Retire the handler and vector only once the hardware source is disabled
   and native execution has drained.

The core refuses to take over already-enabled MSI. It preserves unrelated
control and mask bits, clears stale address-high bits for 64-bit capabilities,
and never writes the pending register or PCI STATUS. A failed read before
programming produces no writes. A failed programming or enable operation
attempts to restore the saved disabled configuration.

A callback reports zero or a negative errno. A failed write may already have
taken effect. If rollback fails, `phase()` remains `unknown` and the snapshot
is retained for retry; no claim is made that the old configuration was restored.
`irq_disabled()` records only whether transport confirmed a disabling write
(or the initial disabled snapshot remains untouched). It never certifies that
an interrupt already in flight has drained. Successful `disable` after an
unknown operation does not permit re-enabling the incomplete message.

PCI INTx policy, MSI-X, IRQ allocation/dispatch/synchronization, DMA and the
Linux `pci_dev`/network API adapters are outside this core. Its presence does
not establish that e1000e is linked, that I219 Ethernet works, or that a
particular ThinkPad has passed a hardware test. Existing native drivers do
not use this core until an explicit adapter is added.

## Tests

Run from the repository root:

```sh
v test kernel/linuxkpi/pcimsicore
```

The byte-addressed configuration model checks all four capability layouts,
full register restoration, reserved neighboring bytes, disabled-state ordering,
already-owned MSI refusal, capability extents, malformed MMC/MME encodings,
address representability, and every read/program/enable/restore failure point.
Write failures are exercised both before and after their hardware side effect.
Persistent failures must leave an unknown state that can be safely disabled
and restored once transport becomes available.

These are host tests of the transaction core, not physical interrupt or
Ethernet qualification.
