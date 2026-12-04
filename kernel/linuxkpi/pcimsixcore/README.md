# Bounded MSI-X transaction core

This pure V module implements PCI MSI-X capability and table transactions for
the native LinuxKPI Ethernet owner. It supports one to three requested vectors
in a table with one to eight advertised entries. Table indices need not be
consecutive. Larger tables are explicitly unsupported.

The register layout and bits follow Linux 6.6.157
[`include/uapi/linux/pci_regs.h`](https://github.com/gregkh/linux/blob/v6.6.157/include/uapi/linux/pci_regs.h).
This module does not allocate vectors, map BARs, dispatch callbacks, or wait for
interrupt completion.

## Owner contract

The caller exclusively owns the PCI function, verifies ordinary MSI is disabled,
and retains the config and mapped-table contexts until restoration succeeds.
It validates the capability's table/PBA BIRs and extents against the owned BARs.
The table callbacks accept byte offsets relative to the start of the table and
perform ordered 32-bit MMIO accesses. They must reject an invalid or stale
mapping. Config callbacks provide checked 16-bit reads and writes.

All operations on a transaction are serialized by its native owner. Do not copy
a live transaction. There are no allocations or waits in the core.

## Registration and release

1. Create an empty transaction in the owner's persistent storage and call
   `prepare(mut transaction, config, table, capability, requests, count)` with a
   fixed three-element request array and an explicit active count. A transaction
   that already owns a snapshot is rejected without reading or writing hardware;
   only its owner can retire that storage after restoration and synchronization.
   Validation rejects
   duplicate/out-of-range indices, malformed capability offsets, pre-enabled
   MSI-X, unsupported table sizes, and unaligned message addresses before writes.
2. Preparation snapshots every advertised table entry, masks the function and
   all entries, and programs only the requested messages. Unrequested firmware
   entries remain masked while the function is owned.
3. Publish a native callback before unmasking its table entry. `enable()` enables
   only the function; it preserves all per-vector masks. Then `unmask(index)`
   admits that individual callback. Other requested vectors remain masked until
   their handlers are published.
4. `mask(index)` stops generation for one vector. Synchronize the native IRQ
   before clearing its callback or releasing its vector. Group `disable()` can
   stop the entire function but does not synchronize any callback.
5. Once the group's callbacks are stopped and drained, call `restore()`. It
   disables/masks the function, restores all original table entries, then
   restores the original disabled capability control. It never writes PBA or
   table/PBA BAR descriptors. Release mappings/vector ownership only after
   successful restoration and native synchronization.

Every hardware write requires a matching readback. A transport error can happen
after a write has taken effect; failed reads or mismatched readbacks are errors
too. Preparation/function-enable failures attempt a bounded restoration. A
failed restoration retains the complete snapshot in `unknown` state for retry.
Per-vector failure does not restore other live vectors: it retains `unknown`
ownership and prevents further enable/unmask operations. A successful `mask()`
or `disable()` may establish quiescence while the transaction remains unknown;
that is not permission to abandon its snapshot or table mapping.

`table_count()` is nonzero only after a complete snapshot, including on later
programming or rollback failure. `irq_disabled()` and `vector_masked()` report
verified hardware quiescence, separately from `phase() == .restored`.

## Hosted tests

Run `v -cc clang -gc none test kernel/linuxkpi/pcimsixcore` from the repository.
The tests exercise this production core through a register transport with
injected failures before and after write side effects. They cover each snapshot
read, preparation/restore write, readback failure and mismatch, failed rollback
and retry, sequential registration in a five-entry table, unrequested entries,
per-vector failure while another callback remains live, prevention of snapshot
replacement, and boundary validation.
