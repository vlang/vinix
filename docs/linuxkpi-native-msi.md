# Native single-MSI ownership

The V adapter in `kernel/linuxkpi/pci_irq_native_amd64_d_linuxkpi.v` supplies real
PCI configuration and native x86 interrupt dispatch for a single MSI vector.
`kernel/c/linuxkpi_pci_irq_native.h` declares its scalar ABI. The driver bridge
must preserve its error and ownership contracts.

## Supported transport

The adapter validates the entire conventional capability chain, rejects an
already enabled MSI or MSI-X owner, and prepares a single MSI message while
MSI is disabled. It targets online CPU zero with an eight-bit physical LAPIC
destination and fixed, edge-triggered delivery. It programs both address
dwords on a 64-bit capability, including a zero high dword, and accesses
message data as 16 bits. Configuration writes are read back and the PCI
vendor/device identity is checked.

The single-MSI allocation entry does not allocate MSI-X groups. The e1000e
binding uses the separate bounded group allocator in
`kernel/linuxkpi/pci_msix_native_amd64_d_linuxkpi.v`, described in
[the e1000e integration](e1000e.md#interrupt-modes-in-the-vm-and-on-the-target).
Legacy shared interrupts, threaded interrupts, affinity changes and nonzero
request flags remain unsupported. The bridge may select single MSI after an
unsuccessful alternative only when that attempt has left no retained ownership.

INTx masking uses the native locked 16-bit COMMAND update, preserving PCI
STATUS and unrelated COMMAND bits. The original INTx-disable bit is restored
only during final release. The driver must already have masked device causes
and stopped DMA before completing teardown; restoring the prior INTx setting
is not a substitute for stopping the device itself.

## Ownership and callback lifetime

1. `allocate` reserves a generation-checked native vector and installs the
   permanent dispatcher before programming the device. MSI remains disabled.
2. `request` installs the callback and context under the IRQ ownership lock,
   masks INTx, and then enables MSI. The callback cannot run with partially
   published state. A request that fails has not admitted its callback.
3. `disable` closes admission and disables MSI without waiting. Successful
   disables nest; `enable` removes one nesting level. An unsuccessful disable
   keeps admission closed and consumes no nesting level.
4. `synchronize` waits for callbacks admitted before its observation point.
   It does not stop a later callback from an enabled source. An IRQ callback
   can still disable or enable its source during a pure synchronization wait.
5. `free_irq` closes admission, disables hardware, waits for accepted callbacks
   to return, and only then detaches the context. It excludes reactivation
   during this wait. A failure or timeout retains the callback and lease.
6. `release` requires a detached callback, restores the saved MSI fields and
   INTx setting, and releases the vector lease. An unsuccessful restoration
   retains all ownership needed for a retry.

The internal `request_atomic` entry performs the same callback publication
and MSI transaction without sleeping. The original-driver facade uses it
while holding its IRQ-save admission gate so a concurrent fault fence cannot
be followed by a late reactivation. The ordinary `request` entry retains its
task-context check.

If masking cannot be verified, `quarantine_detach` may unpublish a callback
only after already admitted callbacks have drained. It retains the vector
lease and the uncertain hardware transaction. The facade first quarantines
DMA and fences new operations; it never treats callback detachment as proof
that DMA stopped. If a Linux void-style unwind cannot drain the callback,
the native boundary stops execution rather than return to code that can
free the callback context.

The bridge must serialize driver lifecycle operations. Waiting is permitted
only in ordinary task context with interrupts and preemption enabled. Wait
timeouts are explicit, from zero (a poll) through 60 seconds. Errors from
these operations cannot be discarded when adapting Linux's void IRQ APIs.

A **nonzero handle returned with an allocation error still owns native
state**. Save it in driver state and attempt release. If release fails, keep
the state and fail checked removal. An all-zero handle means the allocation
has no remaining native ownership. Duplicate allocation by the same owner
returns busy with the existing handle; allocation by a different owner at an
occupied BDF returns busy without transferring that owner's handle.

Each slot has static kernel lifetime. Its handler admits a callback while
holding the same lock used by removal, increments an active count, calls
outside the lock, and decrements the count before EOI. Removal never frees a
context until no accepted callback can use it. A delayed interrupt sees an
idle slot or a valid later owner; it never sees a freed callback. Reused
vectors can therefore deliver a spurious interrupt to a later valid owner.

Managed vectors permanently belong to one static dispatcher bank, including
between leases. They cannot become unrelated permanent native interrupts.
Permanent allocations retain their ascending, non-reusable policy; managed
leases start at the opposite end. A generation mismatch, double release or
exhausted generation cannot release a newer owner.

## Device-core teardown

A driver using this adapter must provide `Driver.remove_checked`. The callback
replaces the old void removal callback and is also invoked after a failed
probe, so it must support partial initialization and retries. Return true
only once callbacks and DMA cannot reach driver-owned state. Returning false
retains `driver_data`, the device record and DMA domain.

A failed probe with failed cleanup remains owned in the failed state. The
binding count includes that retained ownership, and a new driver cannot bind
over it. A failed normal unbind keeps the existing binding. Recovery skips a
reset of partially destroyed state and honors failure to unbind. Existing
drivers with only the void callback keep their original cleanup path.

The ordinary device state and cleanup flag remain protected by the sleeping
binding gate. A separate atomically published lifecycle word supplies
`has_been_removed()` and `removal_pending()` for IRQ paths. These accessors do
not acquire a reference: the checked binding contract pins the record.

Physical removal that cannot quiesce a driver retains its record permanently;
it also retains ancestors needed by a pinned child's parent pointer or bus
context. Repeated removal cannot free a quarantined record. Its removed bit
blocks later configuration accesses to a replacement at the same BDF. There
is currently no force-reclaim API for these records: reclamation would need
a separately established hardware-isolation and reference-lifetime proof.

## Validation

Portable transaction and vector-ownership tests:

```text
v test kernel/linuxkpi/pcimsicore
v test kernel/x86/idt/vectorpool
```

Actual device-core lifecycle code with modeled environmental dependencies:

```text
v run tests/devcore-checked/run.v
```

The runner copies the repository's `kernel/devcore/core.v` unchanged into a
new external state directory, then compiles it with the checked-in fixtures.
Set `VINIX_TEST_STATE` to a new directory and `VEXE` to the compiler if needed.
The cases cover failed-probe quarantine, failed and retried normal removal,
successful rollback, the legacy callback path, physical-removal pinning,
ancestor lifetime and repeated-removal refusal. This is a sequential
lifecycle test, not an SMP or hardware model.

Actual native IRQ lifecycle code with modeled PCI/CPU/scheduler dependencies:

```text
v run tests/linuxkpi-native-irq/run.v
```

This fixture copies the production native IRQ adapters, MSI and MSI-X
transaction cores, capability walker and vector allocator unchanged. It
injects configuration writes that fail before or after taking effect,
verifies callback publication and drainage, and checks retained leases,
late vectors and removed owners. MSI-X cases also exercise the production
MMIO table path, sibling-vector independence and failed group restoration.
It does not emulate the device or prove SMP interleavings.

The checked device core also calls each driver's shutdown-completion guard
after ordinary and retained failed-probe owners have been asked to stop.
An incomplete driver prevents a warm restart from abandoning live DMA
or callback ownership. See [the e1000e integration](e1000e.md).

Build the full x86 kernel with `LINUXKPI=1` to validate the native module and
its ABI, and both architectures for the shared device-core changes. Native
boot tests must exercise actual MSI delivery, an active callback during
free/synchronize, late interrupts, allocation/release churn and failed stop.
The host fixtures do not establish I219 hardware support or validate the
Linux e1000e bridge by themselves.
