# Ethernet backing storage and NAPI runtime

This directory implements native packet backing storage and scheduler
ownership for an Ethernet LinuxKPI binding. It does not define or replace
Linux's sk_buff, skb_shared_info, napi_struct, or net_device. Original Linux
6.6.157 records and their configuration remain the ABI. Connecting this core
alone does not make an Ethernet driver bind, transmit, receive or manage its PHY.

## Operating profile

The initial binding has one TX/RX queue, MTU 1500, linear frames of 14 through
1522 bytes, no shared/cloned packet data or page fragments, and no advertised
TSO, checksum, VLAN acceleration, hardware timestamp, GRO, busy polling,
threaded NAPI or deferred IRQ timer capabilities. The frame limit matches the
existing Vinix Ethernet output buffer. Ordinary wire VLAN frames remain bytes.

The pool has 512 slots with 4096 backing bytes each. The binding reserves
trailing room for the original skb_shared_info and checks its configured size;
the pool does not invent that layout. Supply stable zeroed pool and scheduler
storage once. Runtime operations use fixed arrays and scalar state without
heap allocation. DMA alignment, pinning, mapping and synchronization belong to
the native DMA adapter.

## Ownership and concurrency

Gate is an IRQ-safe serialization primitive restoring the flags returned by
enter. Borrowed views do not create references. Packet bytes are writable only
under the appropriate exclusive backing ownership.

TX and RX callbacks run outside the gate. A separate callback pin protects
storage through synchronous destruction inside ndo_start_xmit. A second
erroneous release cannot consume that pin. NETDEV_TX_OK transfers the submitted
reference to the driver. NETDEV_TX_BUSY retains it for retry or discard by the
caller. BUSY after backing destruction is a reported contract error. RX consumes
its submitted backing hold once whether input accepts, rejects or the epoch has
closed. Duplicate RX cannot consume another owner's retained hold.

Pool refs are native backing holds, not skb->users. Preserve original Linux
reference counting and release the record's backing hold only at its final
destruction. For napi_gro_receive, take one temporary backing hold, set the
full Ethernet span, call receive (which consumes that temporary hold), then
consume the original skb normally. A retained Linux reference then remains
valid. eth_type_trans pulls the Ethernet header: recover the full original MAC
header span before passing bytes to Vinix. The input callback copies before
returning. A BUSY retry preserves the same original skb, including its inline
geometry changes; abort destroys that record and its backing together.

Pool epochs and slot generations never wrap back to valid tokens. A closed
epoch rejects allocation/TX and drops RX without input callbacks. Restart
requires all backing refs and callback pins to retire. Close admission, stop
hardware delivery, drain workers and DMA owners, then free context. Closing
admission does not cancel an already admitted callback.

## NAPI binding contract

Linux 6.6 SCHED, MISSED and DISABLE transitions are preserved. Duplicate
preparation marks MISSED; completion then returns false and queues another
poll. Full-budget polls retain SCHED. Disable blocks new preparation while
already prepared work drains. Successful prepare must always reach enqueue,
even if disable wins in between. Contract faults require the native adapter to
mask/fence the device before releasing resources.

NapiBinding.publish is the only callback under the gate. It only performs a
release store to the original napi_struct.state and cannot lock, sleep or
reenter. Core state is authoritative: route every state writer through this
API. Connecting only __napi_schedule while allowing another writer to mutate
the original state is incorrect.

| Original boundary | Core operation |
| --- | --- |
| netif_napi_add -> netif_napi_add_weight | add, initially SCHED + NPSVC + LISTED |
| napi_enable | enable |
| napi_schedule_prep | prepare |
| __napi_schedule / __napi_schedule_irqoff | enqueue |
| napi_complete_done / napi_complete | complete |
| napi_disable | disable_begin, native wait, disable_finish |
| napi_synchronize | native wait for quiescent after masking source |
| free_netdev NAPI cleanup / __netif_napi_del | disabled remove, then native drain |
| napi_alloc_skb | original record plus backing allocation |
| napi_gro_receive | unaggregated copied input and original skb consumption |

In Linux 6.6.157 schedule_prep, enable, disable, complete_done and
netif_napi_add_weight are external declarations. schedule/reschedule/irqoff
inlines delegate through those boundaries. napi_synchronize is an inline
reader of SCHED; quiescent additionally waits for callback return. Generic
state-writing inlines napi_if_scheduled_mark_missed and
netif_napi_add_tx_weight must be routed or excluded before their use is allowed.
The original Linux layouts must not be replaced with smaller lookalikes.

NapiWake.signal is IRQ-safe and nonblocking. Native event waits sample the event
generation before checking readiness. Workers dispatch while has_work is true
and yield between bounded batches. disable_finish and remove wait for actual
callback return before releasing its pointer, and generation handles reject
deferred work from old registrations.

## e1000e packet declaration inventory

Direct calls in the pinned netdev.c and ethtool.c, including branches excluded
by the initial profile:

- Allocation/lifetime: __netdev_alloc_skb_ip_align, napi_alloc_skb, alloc_skb,
  skb_get, dev_consume_skb_any, dev_kfree_skb, dev_kfree_skb_any, dev_kfree_skb_irq.
- Linear geometry: skb_put, skb_put_padto, skb_reserve, skb_trim, pskb_trim,
  pskb_may_pull, skb_copy_to_linear_data_offset, skb_tail_pointer, skb_tailroom,
  skb_headlen, skb_shinfo.
- Input/classification: eth_type_trans, napi_gro_receive,
  skb_checksum_none_assert, skb_set_hash, __vlan_hwaccel_put_tag.
- Optional offload/metadata branches: __pskb_pull_tail, skb_cow_head,
  skb_fill_page_desc, skb_frag_dma_map, skb_frag_size, skb_is_gso, skb_is_gso_v6,
  skb_checksum_start_offset, skb_network_offset, skb_transport_offset,
  skb_tcp_all_headers, skb_hwtstamps, skb_tstamp_tx, skb_tx_timestamp,
  skb_vlan_tag_get, skb_vlan_tag_present, vlan_get_protocol.

This is a direct-call inventory, not the full transitive linker dependency
list. Original inlines add allocation, padding, fragment and metadata helpers;
compile and audit with actual headers. Unsupported optional operations must be
rejected by real capability policy, never return false success. ethtool
loopback also uses alloc_skb, skb_reserve and skb_put.

Sources: [state/inlines](https://github.com/gregkh/linux/blob/v6.6.157/include/linux/netdevice.h),
[ownership transitions](https://github.com/gregkh/linux/blob/v6.6.157/net/core/dev.c),
[netdev.c](https://github.com/gregkh/linux/blob/v6.6.157/drivers/net/ethernet/intel/e1000e/netdev.c),
[ethtool.c](https://github.com/gregkh/linux/blob/v6.6.157/drivers/net/ethernet/intel/e1000e/ethtool.c).

## Verification

Run `v run tests/linuxkpi/networkcore_run.v`. The runner stages actual source
with deterministic tests and invokes V with
`-nocache -gc none -manualfree -cc clang test`. Generated results stay outside
Git. Tests cover borrowed-frame copying, TX completion/BUSY, RX consume-once,
capacity/reference/generation limits, NAPI missed work, full budgets, disable
races, callback pins and quarantine. A 10,000-iteration TX/BUSY/retry/RX cycle
requires live backing counts to return to zero each time.

Host tests do not establish original Linux record compatibility, native
IRQ/worker behavior, DMA correctness, QEMU traffic or physical I219 link.
Those remain integration gates for the actual binding.

## Native port adapter

kernel/linuxkpi/network_amd64_d_linuxkpi.v supplies the IRQ-safe gates, event-generation
waits, persistent bounded worker and 64-entry TX queue. inet owner 7 has its
own weak send entry and starts with carrier down. Carrier publication, TX and
NAPI run in worker context; lwIP's send callback only copies and queues its
borrowed frame. No ndo callback runs with inet's network lock held.

The declarations are in kernel/c/linuxkpi_network_native_abi.h. No original
Linux record is passed by value. Handles are (epoch uint64, slot uint32,
generation uint64). Callback wrappers preserve the original poll's int32 ABI.

network_begin(ctx, create, ready, submit, discard, fence) returns the port
epoch, or zero without taking ctx. These addresses have these contracts:

- create(ctx, epoch, slot, generation, base, capacity, offset, length) returns
  true after creating one original skb around the existing backing hold.
  False leaves that hold native-owned and retains no original record.
- ready(ctx) reads original queue/carrier/running state and permits submit
  only while the original Linux TX queue permits it.
- submit(ctx, epoch, slot, generation) returns true for NETDEV_TX_OK, false
  for NETDEV_TX_BUSY. The same original record survives a BUSY retry.
- discard(ctx, epoch, slot, generation) consumes the original queued skb;
  its final destruction releases the backing through packet_release.
- fence(ctx) stops hardware and IRQ delivery after a detected runtime
  contract fault. It does not free context or call a blocking NAPI disable
  from the polling worker.

The original queue-wake path must call network_tx_wake(epoch). The worker
checks ready before submit and blocks after BUSY until that notification.
A notification during ready/submit is remembered, preventing a lost wake.
A queue not yet converted to an original skb remains native-owned.

Lifecycle control is serialized by the facade. Begin precedes original NAPI
registration. Successful original probe and ndo_open precede network_attach.
Carrier events can be recorded before attach but cannot start DHCP before it.
To remove, call network_close_begin, network_tx_drain, original ndo_stop and
NAPI removal, then network_close_finish before freeing the original net_device
or callback context. Also drain the original driver's workqueues, timers,
IRQ handlers and DMA owners according to its removal protocol. A false finish
retains the context; it never fabricates completion. Faults close admissions
and fence hardware while preserving resources for this teardown.

packet_allocate returns the backing base and writes slot/generation outputs;
kind 0 is TX, 1 is RX. packet_span sets linear geometry. packet_retain/release
operate on native holds. packet_input takes and consumes its own temporary
RX backing hold; its caller still consumes the original skb afterward.
It receives the full Ethernet offset/length, including the MAC header.

napi_add stores stable original-pointer poll/publication wrappers in a fixed
ledger. The remaining napi_* exports map to their core names. disable and
synchronize wait using native event generations and reject a wait from the
polling worker itself. Normal completion wakes synchronize waiters after
the callback pin drops, even when there is no remaining work.

The permanent worker and fixed backing are allocated/retained once per boot
on first use, never once per packet or reconnect. Worker constructor failure
is unwound and is retryable. The adapter exposes capability boundaries;
the original Linux skb/netdev construction is in networkheadercore and needs
its own genuine-header compilation and runtime validation before any
controller may be enabled.
