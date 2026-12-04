# DMA ownership for Linux driver bindings

This V runtime owns coherent allocations and streaming bounce mappings for one
device binding. The backend provides native DMA allocation/free, byte copying,
zeroing, ordering barriers and an IRQ-safe metadata lock. It is independent of
Linux record layouts; a Linux ABI adapter must use genuine upstream declarations.

## Contracts

- A binding generation is nonzero and never reused. Open/reopen is serialized
  by the device owner after all previous callers have drained.
- Every streaming map receives its own private native DMA allocation. Source
  objects sharing a CPU page do not share a mapping lifetime or expose the
  surrounding page to the device.
- TO_DEVICE and BIDIRECTIONAL mappings copy into that allocation before their
  address is published. FROM_DEVICE storage is cleared. Synchronization accepts
  checked subranges, applies ordering and copies in the required direction.
- Unmap/free must match the device context, generation, address, size, kind and
  direction. Coherent free also matches the original CPU address. A mismatch
  does not release memory. Concurrent use of the same mapping returns busy.
- Native callbacks execute without the metadata lock. In-flight reservations,
  copies and frees pin the operation count; shutdown cannot release their state.
- Each context has 1,024 records and a 16 MiB per-buffer limit. Exhaustion fails
  without changing live mappings or returning a usable DMA address.
- Mask acceptance records contiguous address limits; allocation still validates
  the returned bus range. The native owner must configure its DMA domain before
  concurrent allocations. Mask changes are refused while storage is owned.

## Device teardown

Call begin_close before stopping the driver to refuse new maps while existing
sync/unmap/free operations remain available. Drain driver callbacks, workers and
interrupt handlers and stop or isolate device DMA before finish_close(true).
The core's operation count alone is not proof those external callers have ended.

A failed hardware stop uses finish_close(false), which quarantines all private
DMA storage. The device owner must retain the native binding and domain too:
letting devcore call dma.release at that point would defeat quarantine. Retry
finish_close(true) only once native isolation or hardware quiescence is real.

Final shutdown cancels leftover mappings without copying into their original
packet pointers. It frees only private DMA storage. Normal unmap performs the
required final copyback. A closed context can reopen with a greater generation.

## Tests and qualification

Run v test kernel/linuxkpi/dmacore. Deterministic backend interleavings cover
allocation failure, all directions, partial sync, shared CPU storage, exact free
validation, masks, capacity, teardown during allocation/copy, same-map contention,
quarantine and retry, stale generations, and repeated lifetimes. Backend callbacks
assert that no allocator/copy/free/barrier runs under the core lock.

These host tests do not establish PCI binding, IOMMU hardware behavior, Linux
page-to-address conversion, native IRQ draining, or Ethernet packet operation.
