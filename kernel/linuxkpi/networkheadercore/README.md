# Original Linux Ethernet binding

This module implements the original Linux 6.6.157 skb, NAPI and net_device
boundary for the single-port e1000e runtime. The declarations in net_types.v
are V field views into the records from the original Linux headers.
Allocation sizes, alignment, bitfields, unions and inline accessors come from
those headers; there are no replacement Linux record definitions.

Build every file in this module against the same e1000e_profile.h and original
headers as the unmodified driver. The scalar native adapter remains a separate
module. The contract namespaces Linux u64/timezone/ffs/fls as the existing
headercore does, and checks key ABI widths and layout assumptions. It must be
compiled with the PCI/device and DMA files in this module, not by itself.

## Interrupt ownership

PCI interrupt records are fixed per owner: one record for MSI, or up to three
records for MSI-X. Each record retains its native vector handle, original
callback and argument until native callback drainage succeeds. All-vector
fences close admission before device state can retire.

MSI-X accepts tables of at most eight entries, with table and pending-bit
array in the same claimed memory BAR. The facade validates the complete
extent and retains its exact ioremap lease through native group teardown.
Native code independently checks capability state, BAR identity, mapping,
entry indices and ownership. It snapshots and masks every advertised entry,
including unused entries. An entry is unmasked only after its callback is
published; function enable does not expose unrequested firmware messages.

The pinned e1000e version can request only part of its MSI-X group before
calling pci_disable_msix on an error path. That void cleanup must not release
live callbacks. The facade fences and quarantines the owner, joins and
unpublishes earlier callbacks, and retains the group and mapping. Failure to
join is a fatal contract violation. Normal removal frees each handler before
group restoration and releases the table lease only after the native group
has released every vector.

## Packet ownership

Each original skb record owns one native backing hold. Its actual skb->users
counter is authoritative: unchanged skb_get/skb_unref operations therefore
work without a shadow reference count. Final destruction removes the binding,
runs an original destructor when present, frees metadata, and releases exactly
one backing hold. A reference retained by the original driver keeps both the
skb and its backing alive.

Native TX creates one original linear skb around copied storage. NETDEV_TX_BUSY
retains this same record for retry; NETDEV_TX_OK transfers its reference to the
driver. A native private callback pin protects synchronous completion during
ndo_start_xmit. The original packet has no socket, fragments, GSO, checksum or
VLAN insertion request. A TX batch contains exactly one packet, so the mapped
netdev_xmit_more always returns false and the driver rings its doorbell.

RX delivery restores the complete Ethernet span after eth_type_trans pulled
its MAC header. Native packet_input takes and consumes a temporary backing
hold, then the facade consumes the submitted original skb reference. The
native lwIP receive path copies synchronously. Any separately retained Linux
skb reference remains valid after delivery.

The supported allocation is bounded linear storage at MTU 1500. Cloning,
page fragments and head expansion return allocation/unsupported errors rather
than creating partial shared owners. Existing inline operations that need no
expansion continue to operate on the original fields. Padding writes actual
zero bytes with checked tailroom. Timestamp delivery follows Linux's no-socket
case; this profile does not advertise timestamp socket queues.

## NAPI state

Every e1000e state writer routes through the scheduler: add, enable,
schedule_prep, __napi_schedule, complete_done, disable and remove. Actual
napi_struct.state is published atomically from this single authority.
napi_schedule/reschedule/complete and netif_napi_add remain original inlines
delegating to those functions. The wrapper preserves the complete original
header and redirects only napi_synchronize and netdev_xmit_more.

The synchronize replacement waits for callback return as well as SCHED clear.
That prevents an original napi_struct from being freed while a poll callback
is unwinding after completion. Native generations reject stale registrations.
The target uses neither busy polling nor threaded NAPI; direct state-writing
helpers such as napi_if_scheduled_mark_missed are outside this binding and
must be routed through the scheduler before adding any driver that uses them.
Original GRO storage is initialized, but packets are delivered individually;
GRO aggregation is not advertised.

## Device lifecycle and control

alloc_netdev_mqs creates the genuine net_device plus its aligned private tail,
one original TX queue, one RX queue and primary hardware address. It starts a
native epoch before the original driver calls netif_napi_add. device_initialize
provides the actual embedded-device kref. register_netdev only publishes
registration; it never calls ndo_open during the original PCI probe.

After successful probe, the PCI bridge calls
vinix_linuxkpi_network_device_activate(netdev, fence_context, fence_fn).
Activation installs the permanent hardware-fence callback, applies MTU 1500
and zero offload features, calls original ndo_open, and attaches to inet owner
7. No carrier-up/DHCP publication precedes successful open and attach.

The native stack owns multicast membership but provides no per-group hardware
address notification through this scalar bridge. Activation requests
IFF_ALLMULTI so original e1000e admits IPv6 neighbor discovery and joined
multicast groups; inet performs final destination filtering. Unicast and
broadcast filtering remain programmed by the original driver.

Epoch admission requires the existing kernel CSPRNG to be securely seeded.
netdev_rss_key_fill obtains one 52-byte key from krandom and reuses it throughout
the boot, including reset and rebind. It never substitutes deterministic bytes
or publishes a partially initialized key. Link-mode conversion helpers use the
original mask width, report any high bits lost by the legacy representation,
and always update its lower 32 bits. The generic timestamp-information helper
returns EOPNOTSUPP with no capability bits and PHC index -1. The original
e1000e-specific ethtool callback adds its hardware capabilities independently;
this profile does not expose that optional control frontend to userspace.

RTNL is a real LinuxKPI mutex. Native TX uses mutex_trylock, never a blocking
lock: teardown holds RTNL while draining native TX. A failed try retains the
same skb as BUSY, and external rtnl_unlock wakes the native worker. This also
serializes original reset/control operations against ndo_start_xmit. Native
callbacks never enter the driver while inet's network lock is held.

The checked PCI removal sequence is:

1. Fence and synchronize interrupt delivery, and clear PCI bus-master enable.
2. Call network_device_prepare_remove to close native admissions and drain
   native TX submissions. This does not call ndo_stop; it releases RTNL before
   entering original remove.
3. Original pci_driver.remove cancels its own timers and work before calling
   unregister_netdev. The unregister facade then calls original ndo_stop once,
   preserves PRESENT through the stop, and requires backing ownership to drain.
4. Original free_netdev removes NAPI and requires native close_finish before
   dropping the initial device reference. The final release callback frees
   metadata only after all other actual device references have gone.
5. Query network_device_released through retained scalar identity and lifecycle
   proof. It requires either no open attempt or a successful real stop, and
   excludes failed open/stop or a still-live device at the same address. It
   never dereferences the old net_device after original remove.
6. Close DMA admission and complete checked DMA/PCI retirement only after that
   proof, interrupt cleanup, and all outstanding mapping/user checks.

A failed ndo_open is recorded separately by network_device_open_failed and is
quarantined. A successful open followed by failed native attachment remains
owned for original remove to cancel work before the real stop. Clearing PCI
bus-master enable alone is not accepted as proof that DMA completed.

A failed preparation or incomplete checked retirement retains the whole owner.
Once original cleanup calls the void unregister API, a failed stop or backing
drain invokes the native BUG path; returning would let the original destructor
free resources still in use. Outstanding references or incomplete final NAPI
removal also prevent storage retirement.

## Verification boundary

The portable packet/NAPI tests exercise the production algorithms in
../networkcore. They do not prove this original-record facade, native locking,
IRQ delivery, DMA completion or physical hardware. This module requires the
genuine-header compile/link audit, successful kernel build, QEMU 82574 traffic
and checked removal tests, then I219 hardware validation before claiming a
working imported driver. No replacement-header compile test counts as that
proof.
