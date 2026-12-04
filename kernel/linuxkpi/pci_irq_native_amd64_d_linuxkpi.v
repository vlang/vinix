// SPDX-License-Identifier: GPL-2.0-only
// Native, single-vector, fixed-destination PCI MSI for the Linux driver bridge.
// All implementation and ownership live in V. The C header is scalar ABI only.
@[has_globals]
module linuxkpi

import devcore
import katomic
import klock
import linuxkpi.pcimsicore
import pci
import sched
import x86.apic
import x86.cpu.local as cpulocal
import x86.hpet as hpet_clock
import x86.idt
import x86.idt.vectorpool

#include "pci_config.h"
#include "linuxkpi_pci_irq_native.h"
#include "stack_slots.h"
fn C.vinix_stack_alloc(u64) voidptr

fn C.vinix_pci_config_read(u32, u32, u32, u32, u64, u32, &u32) i32
fn C.vinix_pci_config_write(u32, u32, u32, u32, u64, u32, u32) i32
fn C.vinix_pci_config_update_command(u32, u32, u32, u32, u16, u16) i32

type PciIrqCallback = fn (u32, voidptr) i32

const pci_irq_invalid = i32(-22)
const pci_irq_busy = i32(-16)
const pci_irq_io = i32(-5)
const pci_irq_no_device = i32(-19)
const pci_irq_no_space = i32(-28)
const pci_irq_unsupported = i32(-95)
const pci_irq_timeout = i32(-110)
const pci_irq_deadlock = i32(-35)
const pci_irq_overflow = i32(-75)
const pci_irq_intx_disable = u16(1) << 10
const pci_irq_max_wait_ns = u64(60000000000)

struct PciIrqSlot {
mut:
	occupied bool
	lease vectorpool.Lease
	// Checked devcore removal pins this record until the handle is released.
	// An owner marked removed must never access a replacement at the same BDF.
	owner &devcore.Device = unsafe { nil }
	bdf u32
	identity u32
	mode PciIrqMode
	msix_group &PciMsixGroup = unsafe { nil }
	msix_entry u16
	msi_capability u16
	transaction pcimsicore.Transaction
	original_intx_disabled bool
	intx_touched bool
	registered bool
	accepting bool
	busy bool
	detaching bool
	active u32
	disable_depth u32
	callback PciIrqCallback = unsafe { nil }
	dev_id voidptr
	// Saturating observations only; callback ownership remains in active.
	entries u32
	admitted u32
	completed u32
	last_result i32
	requested_at u64
}

struct PciIrqDiagnostic {
mut:
	report bool
	msix bool
	table_index u32
	bdf u32
	vector u32
	generation u64
	elapsed_us u64
	entries u32
	admitted u32
	completed u32
	active u32
	last_result i32
	disable_depth u32
	config_status i32
	command u32
	control u32
	address_low u32
	address_high u32
	data u32
	mask u32
	pending u32
}

__global (
	pci_irq_lock klock.Lock
	// Neither the slots nor their dispatcher are freed. Accepted callbacks
	// hold their dev_id through active, independent of late LAPIC deliveries.
	pci_irq_slots [256]PciIrqSlot
	pci_irq_diagnostic_reports u32
)

// Called with pci_irq_lock held. The token includes the vector generation.
fn pci_irq_lookup(handle u64) ?&PciIrqSlot {
	lease := vectorpool.from_token(handle)
	if lease.generation == 0 || u16(lease.vector) < vectorpool.first_vector
		|| u16(lease.vector) >= vectorpool.end_vector {
		return none
	}
	slot := unsafe { &pci_irq_slots[lease.vector] }
	if !slot.occupied || slot.lease != lease { return none }
	return slot
}

fn pci_irq_transport_status(status i32) i32 {
	if status == 0 { return 0 }
	return if status == 1 { pci_irq_invalid } else { pci_irq_no_device }
}

fn pci_irq_raw_read(bdf u32, offset u16, width u8) (u32, i32) {
	value := unsafe { &u32(C.vinix_stack_alloc(4)) }
	unsafe { *value = 0 }
	status := C.vinix_pci_config_read(0, bdf >> 8, (bdf >> 3) & 31,
		bdf & 7, u64(offset), u32(width), value)
	return unsafe { *value }, pci_irq_transport_status(status)
}

fn pci_irq_capability_read(bdf u32, offset u16, width u8) (u32, int) {
	value, status := pci_irq_raw_read(bdf, offset, width)
	return value, int(status)
}

// Config transactions never allocate or sleep; their native transport lock is
// taken inside pci_irq_lock. The owner must not release devcore ownership while
// this slot is live. The checked removal callback enforces that at teardown.
fn pci_irq_check_device(slot &PciIrqSlot) i32 {
	if slot.owner == unsafe { nil } || slot.owner.has_been_removed() {
		return pci_irq_no_device
	}
	identity, status := pci_irq_raw_read(slot.bdf, 0, 4)
	if status != 0 { return status }
	if identity != slot.identity || u16(identity) == 0xffff {
		return pci_irq_no_device
	}
	return 0
}

fn pci_irq_config_read(context voidptr, offset u16, width u8) (u32, i32) {
	slot := unsafe { &PciIrqSlot(context) }
	status := pci_irq_check_device(slot)
	if status != 0 { return u32(0), status }
	return pci_irq_raw_read(slot.bdf, offset, width)
}

fn pci_irq_config_write(context voidptr, offset u16, width u8, value u32) i32 {
	slot := unsafe { &PciIrqSlot(context) }
	present := pci_irq_check_device(slot)
	if present != 0 { return present }
	status := C.vinix_pci_config_write(0, slot.bdf >> 8, (slot.bdf >> 3) & 31,
		slot.bdf & 7, u64(offset), u32(width), value)
	if status != 0 { return pci_irq_transport_status(status) }
	// The native transport cannot detect an unplugged function on a write.
	// Confirm both identity and the writable MSI register after completion.
	actual, read_status := pci_irq_config_read(context, offset, width)
	if read_status != 0 { return read_status }
	mask := if width == 1 { u32(0xff) } else if width == 2 { u32(0xffff) } else { ~u32(0) }
	return if actual == (value & mask) { i32(0) } else { pci_irq_io }
}

fn pci_irq_set_intx_disabled(mut slot PciIrqSlot, disabled bool) i32 {
	status := pci_irq_check_device(slot)
	if status != 0 { return status }
	// Mark before the transport: failure may occur after a write took effect.
	slot.intx_touched = true
	clear := if disabled { u16(0) } else { pci_irq_intx_disable }
	set := if disabled { pci_irq_intx_disable } else { u16(0) }
	result := C.vinix_pci_config_update_command(0, slot.bdf >> 8,
		(slot.bdf >> 3) & 31, slot.bdf & 7, clear, set)
	if result != 0 { return pci_irq_transport_status(result) }
	command, read_status := pci_irq_config_read(voidptr(slot), 4, 2)
	if read_status != 0 { return read_status }
	return if ((u16(command) & pci_irq_intx_disable) != 0) == disabled {
		i32(0)
	} else { pci_irq_io }
}

fn pci_irq_source_requestable(slot &PciIrqSlot) bool {
	if slot.mode == .msix {
		group := slot.msix_group
		if group == unsafe { nil } || !group.occupied { return false }
		phase := group.transaction.phase()
		return phase == .prepared || phase == .disabled || phase == .enabled
	}
	return slot.transaction.phase() == .prepared || slot.transaction.phase() == .disabled
}

// The caller has published this vector's callback under pci_irq_lock. Enabling
// an MSI-X function leaves every table entry masked; only this entry is armed.
fn pci_irq_source_request(mut slot PciIrqSlot) i32 {
	if slot.mode == .msix {
		mut group := slot.msix_group
		mut status := pci_msix_set_intx_disabled(mut group, true)
		if status == 0 && group.transaction.phase() != .enabled {
			status = group.transaction.enable()
		}
		if status == 0 { status = group.transaction.unmask(slot.msix_entry) }
		return status
	}
	mut status := pci_irq_set_intx_disabled(mut slot, true)
	if status == 0 { status = slot.transaction.enable() }
	return status
}

fn pci_irq_source_disable(mut slot PciIrqSlot) i32 {
	if slot.mode == .msix {
		mut group := slot.msix_group
		return group.transaction.mask(slot.msix_entry)
	}
	return slot.transaction.disable()
}

fn pci_irq_source_enable(mut slot PciIrqSlot) i32 {
	if slot.mode == .msix {
		mut group := slot.msix_group
		return group.transaction.unmask(slot.msix_entry)
	}
	return slot.transaction.enable()
}

// Called with pci_irq_lock held at free_irq, before disabling the source.
// These reads have no acknowledgement side effect; device ICR is never read.
// The report is bounded across the boot and printed after dropping the lock.
fn pci_irq_diagnostic_read(mut report PciIrqDiagnostic, slot &PciIrqSlot,
	offset u16, width u8) u32 {
	if report.config_status != 0 { return 0 }
	value, status := pci_irq_config_read(voidptr(slot), offset, width)
	report.config_status = status
	return value
}

fn pci_irq_diagnostic_table_read(mut report PciIrqDiagnostic, slot &PciIrqSlot,
	offset u32) u32 {
	if report.config_status != 0 { return 0 }
	value, status := pci_msix_table_read(voidptr(slot.msix_group), offset)
	report.config_status = status
	return value
}

fn pci_irq_diagnostic_snapshot(slot &PciIrqSlot) PciIrqDiagnostic {
	if pci_irq_diagnostic_reports >= 8 { return PciIrqDiagnostic{} }
	pci_irq_diagnostic_reports++
	mut report := PciIrqDiagnostic{
		report: true
		msix: slot.mode == .msix
		table_index: u32(slot.msix_entry)
		bdf: slot.bdf
		vector: u32(slot.lease.vector)
		generation: slot.lease.generation
		elapsed_us: (hpet_clock.nanoseconds() - slot.requested_at) / 1000
		entries: slot.entries
		admitted: slot.admitted
		completed: slot.completed
		active: slot.active
		last_result: slot.last_result
		disable_depth: slot.disable_depth
	}
	report.command = pci_irq_diagnostic_read(mut report, slot, 4, 2)
	if slot.mode == .msix {
		report.control = pci_irq_diagnostic_read(mut report, slot, slot.msix_group.capability + 2, 2)
		offset := u32(slot.msix_entry) * 16
		report.address_low = pci_irq_diagnostic_table_read(mut report, slot, offset)
		report.address_high = pci_irq_diagnostic_table_read(mut report, slot, offset + 4)
		report.data = pci_irq_diagnostic_table_read(mut report, slot, offset + 8)
		report.mask = pci_irq_diagnostic_table_read(mut report, slot, offset + 12)
		return report
	}
	capability := slot.msi_capability
	report.control = pci_irq_diagnostic_read(mut report, slot, capability + 2, 2)
	report.address_low = pci_irq_diagnostic_read(mut report, slot, capability + 4, 4)
	wide := report.control & 0x80 != 0
	if wide {
		report.address_high = pci_irq_diagnostic_read(mut report, slot, capability + 8, 4)
	}
	data_offset := capability + if wide { u16(12) } else { u16(8) }
	report.data = pci_irq_diagnostic_read(mut report, slot, data_offset, 2)
	if report.control & 0x100 != 0 {
		mask_offset := capability + if wide { u16(16) } else { u16(12) }
		report.mask = pci_irq_diagnostic_read(mut report, slot, mask_offset, 4)
		report.pending = pci_irq_diagnostic_read(mut report, slot, mask_offset + 4, 4)
	}
	return report
}

fn pci_irq_diagnostic_print(report PciIrqDiagnostic, disable_status i32) {
	if !report.report { return }
	kind := if report.msix { c'MSI-X' } else { c'MSI' }
	C.kprintf(c'linuxkpi: PCI %s free 0000:%02x:%02x.%u irq=%u gen=%llu elapsed-us=%llu entries=%u admitted=%u completed=%u active=%u result=%d depth=%u disable-status=%d\n',
		kind, report.bdf >> 8, (report.bdf >> 3) & 31, report.bdf & 7,
		report.vector, report.generation, report.elapsed_us, report.entries,
		report.admitted, report.completed, report.active, report.last_result,
		report.disable_depth, disable_status)
	if report.msix {
		C.kprintf(c'linuxkpi: PCI MSI-X config irq=%u entry=%u status=%d command=%04x control=%04x address=%08x:%08x data=%08x vector-control=%08x\n',
			report.vector, report.table_index, report.config_status, report.command,
			report.control, report.address_high, report.address_low, report.data, report.mask)
		return
	}
	C.kprintf(c'linuxkpi: PCI MSI config irq=%u status=%d command=%04x control=%04x address=%08x:%08x data=%04x mask=%08x pending=%08x\n',
		report.vector, report.config_status, report.command, report.control,
		report.address_high, report.address_low, report.data, report.mask, report.pending)
}

fn pci_irq_interrupt(vector u32, _frame &cpulocal.GPRState) {
	if vector >= 256 {
		apic.lapic_eoi()
		return
	}
	pci_irq_lock.acquire()
	mut slot := unsafe { &pci_irq_slots[vector] }
	if slot.occupied && slot.entries != ~u32(0) { slot.entries++ }
	if !slot.occupied || !slot.registered || !slot.accepting
		|| slot.callback == unsafe { nil } || slot.active == ~u32(0) {
		pci_irq_lock.release()
		apic.lapic_eoi()
		return
	}
	slot.active++
	if slot.admitted != ~u32(0) { slot.admitted++ }
	callback := slot.callback
	dev_id := slot.dev_id
	pci_irq_lock.release()
	// Never invoke foreign driver code while holding the ownership lock.
	result := callback(vector, dev_id)
	pci_irq_lock.acquire()
	if slot.completed != ~u32(0) { slot.completed++ }
	slot.last_result = result
	slot.active--
	pci_irq_lock.release()
	apic.lapic_eoi()
}

fn pci_irq_discard_slot(mut slot PciIrqSlot) i32 {
	if slot.mode == .msix { return pci_irq_invalid }
	if slot.registered || slot.active != 0 || slot.accepting { return pci_irq_busy }
	if !idt.release_managed_vector(slot.lease, voidptr(pci_irq_interrupt)) {
		return pci_irq_io
	}
	unsafe { *slot = PciIrqSlot{} }
	return 0
}

fn pci_irq_write_outputs(slot &PciIrqSlot, handle &u64, irq &u32) {
	unsafe {
		*handle = slot.lease.token()
		*irq = u32(slot.lease.vector)
	}
}

// On error, a nonzero output handle is retained ownership requiring release()
// or a later retry. It must be kept in driver_data even when probe fails. An
// all-zero handle means no native IRQ state remains owned by this call.
@[export: 'vinix_linuxkpi_pci_msi_allocate']
fn pci_msi_allocate(native_owner voidptr, out_handle &u64, out_irq &u32) i32 {
	if out_handle == unsafe { nil } || out_irq == unsafe { nil } {
		return pci_irq_invalid
	}
	unsafe { *out_handle = 0; *out_irq = 0 }
	if !smp_boot_context() { return pci_irq_deadlock }
	if native_owner == unsafe { nil } { return pci_irq_invalid }
	devcore.freeze_bindings()
	defer { devcore.thaw_bindings() }
	mut owner := &devcore.Device(unsafe { nil })
	for index in 0 .. devcore.device_count() {
		candidate := devcore.device_at(index)
		if voidptr(candidate) == native_owner { owner = candidate; break }
	}
	if owner == unsafe { nil } || owner.bus != .pci || owner.pci == unsafe { nil }
		|| owner.state == .removed || owner.driver == unsafe { nil } {
		return pci_irq_no_device
	}
	if owner.removal_pending() { return pci_irq_busy }
	// A void removal callback cannot communicate failed interrupt quiescence.
	if owner.driver.remove_checked == unsafe { nil } { return pci_irq_unsupported }
	if cpu_locals.len == 0 || katomic.load(&cpu_locals[0].online) == 0
		|| cpu_locals[0].lapic_id > 255 {
		return pci_irq_unsupported
	}
	bdf := (u32(owner.pci.bus) << 8) | (u32(owner.pci.slot) << 3) | u32(owner.pci.function)
	identity := (u32(owner.device) << 16) | u32(owner.vendor)
	actual, present := pci_irq_raw_read(bdf, 0, 4)
	if present != 0 { return present }
	if actual != identity || u16(identity) == 0xffff { return pci_irq_no_device }
	capabilities, cap_status := pci.capabilities_read(bdf, owner.pci.header_type & 0x7f,
		pci_irq_capability_read)
	if cap_status != 0 { return pci_irq_io }
	if capabilities.msi_offset == 0 { return pci_irq_unsupported }
	if capabilities.msix_offset != 0 {
		control, status := pci_irq_raw_read(bdf, capabilities.msix_offset + 2, 2)
		if status != 0 { return status }
		if control & 0x8000 != 0 { return pci_irq_busy }
	}
	pci_irq_lock.acquire()
	defer { pci_irq_lock.release() }
	for index in int(vectorpool.first_vector) .. int(vectorpool.end_vector) {
		existing := unsafe { &pci_irq_slots[index] }
		if !existing.occupied { continue }
		if voidptr(existing.owner) == native_owner {
			if existing.mode == .msi { pci_irq_write_outputs(existing, out_handle, out_irq) }
			return pci_irq_busy
		}
		if existing.bdf == bdf { return pci_irq_busy }
	}
	lease := idt.allocate_managed_vector(voidptr(pci_irq_interrupt)) or {
		return pci_irq_no_space
	}
	mut slot := unsafe { &pci_irq_slots[lease.vector] }
	unsafe {
		*slot = PciIrqSlot{
			occupied: true
			lease: lease
			owner: owner
			bdf: bdf
			identity: identity
			msi_capability: capabilities.msi_offset
		}
	}
	command, command_status := pci_irq_config_read(voidptr(slot), 4, 2)
	if command_status != 0 {
		cleanup := pci_irq_discard_slot(mut slot)
		if cleanup != 0 {
			pci_irq_write_outputs(slot, out_handle, out_irq)
			return cleanup
		}
		return command_status
	}
	slot.original_intx_disabled = u16(command) & pci_irq_intx_disable != 0
	tx, status := pcimsicore.prepare(pcimsicore.Config{
		context: voidptr(slot)
		read: pci_irq_config_read
		write: pci_irq_config_write
	}, capabilities.msi_offset, pcimsicore.Message{
		address_low: u32(0xfee00000) | (cpu_locals[0].lapic_id << 12)
		address_high: 0
		// Physical, fixed delivery; edge triggered with asserted level.
		data: (u16(1) << 14) | u16(lease.vector)
	})
	slot.transaction = tx
	if status != 0 && (!slot.transaction.has_snapshot() || slot.transaction.phase() == .restored) {
		cleanup := pci_irq_discard_slot(mut slot)
		if cleanup != 0 {
			pci_irq_write_outputs(slot, out_handle, out_irq)
			return cleanup
		}
		return status
	}
	pci_irq_write_outputs(slot, out_handle, out_irq)
	return status
}

@[export: 'vinix_linuxkpi_pci_msi_request']
fn pci_msi_request(handle u64, handler voidptr, dev_id voidptr, flags u64) i32 {
	if !smp_boot_context() { return pci_irq_deadlock }
	return pci_msi_request_atomic(handle, handler, dev_id, flags)
}

// Nonwaiting publication. The facade validates task context, holds its
// lifecycle mutex, and serializes this transaction with its IRQ-safe fence.
@[export: 'vinix_linuxkpi_pci_msi_request_atomic']
fn pci_msi_request_atomic(handle u64, handler voidptr, dev_id voidptr, flags u64) i32 {
	if handler == unsafe { nil } { return pci_irq_invalid }
	// No shared, threaded, oneshot, affinity or no-autoenable emulation.
	if flags != 0 { return pci_irq_unsupported }
	pci_irq_lock.acquire()
	defer { pci_irq_lock.release() }
	mut slot := pci_irq_lookup(handle) or { return pci_irq_invalid }
	if slot.busy || slot.registered || slot.active != 0 || slot.owner.removal_pending() {
		return pci_irq_busy
	}
	if !pci_irq_source_requestable(slot) { return pci_irq_invalid }
	slot.callback = unsafe { PciIrqCallback(handler) }
	slot.dev_id = dev_id
	slot.registered = true
	slot.accepting = true
	slot.disable_depth = 0
	slot.requested_at = hpet_clock.nanoseconds()
	// An IRQ arriving while these writes complete waits for this same lock.
	// The callback is either fully published or withdrawn before it can run.
	status := pci_irq_source_request(mut slot)
	if status != 0 {
		slot.accepting = false
		slot.registered = false
		slot.callback = unsafe { nil }
		slot.dev_id = unsafe { nil }
	}
	return status
}

// Close admission first, then stop hardware production. No waiting, so this
// is usable by a hardirq callback (the Linux disable_irq_nosync operation).
// A failed disable closes admission but does not consume a nesting level.
@[export: 'vinix_linuxkpi_pci_msi_disable']
fn pci_msi_disable(handle u64) i32 {
	pci_irq_lock.acquire()
	defer { pci_irq_lock.release() }
	mut slot := pci_irq_lookup(handle) or { return pci_irq_invalid }
	// A hardirq callback may disable itself while another CPU synchronizes.
	// Only detach excludes callback-side control of the live interrupt.
	if slot.busy && slot.detaching { return pci_irq_busy }
	if !slot.registered { return pci_irq_invalid }
	if slot.disable_depth == ~u32(0) { return pci_irq_overflow }
	slot.accepting = false
	status := pci_irq_source_disable(mut slot)
	if status != 0 { return status }
	slot.disable_depth++
	return 0
}

@[export: 'vinix_linuxkpi_pci_msi_enable']
fn pci_msi_enable(handle u64) i32 {
	pci_irq_lock.acquire()
	defer { pci_irq_lock.release() }
	mut slot := pci_irq_lookup(handle) or { return pci_irq_invalid }
	if (slot.busy && slot.detaching) || slot.owner.removal_pending() { return pci_irq_busy }
	if !slot.registered || slot.disable_depth == 0 { return pci_irq_invalid }
	if slot.disable_depth > 1 { slot.disable_depth--; return 0 }
	status := pci_irq_source_enable(mut slot)
	if status != 0 { return status }
	slot.disable_depth = 0
	slot.accepting = true
	return 0
}

// The caller has set busy and, for free_irq, closed admission. Nothing waits
// with an IRQ-safe lock held. A timeout retains all callback/lease ownership.
fn pci_irq_wait(handle u64, timeout_ns u64, detach bool) i32 {
	started := hpet_clock.nanoseconds()
	for {
		pci_irq_lock.acquire()
		mut slot := pci_irq_lookup(handle) or {
			pci_irq_lock.release()
			return pci_irq_invalid
		}
		if slot.active == 0 {
			if detach {
				slot.registered = false
				slot.callback = unsafe { nil }
				slot.dev_id = unsafe { nil }
				slot.disable_depth = 0
			}
			slot.busy = false
			slot.detaching = false
			pci_irq_lock.release()
			return 0
		}
		if hpet_clock.nanoseconds() - started >= timeout_ns {
			slot.busy = false
			slot.detaching = false
			pci_irq_lock.release()
			return pci_irq_timeout
		}
		pci_irq_lock.release()
		sched.yield(true)
	}
}

// Like Linux synchronize_irq, this waits for callbacks already admitted; it
// does not prevent a later callback unless the caller disabled the source.
@[export: 'vinix_linuxkpi_pci_msi_synchronize']
fn pci_msi_synchronize(handle u64, timeout_ns u64) i32 {
	if !smp_boot_context() { return pci_irq_deadlock }
	if timeout_ns > pci_irq_max_wait_ns { return pci_irq_invalid }
	pci_irq_lock.acquire()
	mut slot := pci_irq_lookup(handle) or {
		pci_irq_lock.release()
		return pci_irq_invalid
	}
	if slot.busy { pci_irq_lock.release(); return pci_irq_busy }
	slot.busy = true
	slot.detaching = false
	pci_irq_lock.release()
	return pci_irq_wait(handle, timeout_ns, false)
}

@[export: 'vinix_linuxkpi_pci_msi_free_irq']
fn pci_msi_free_irq(handle u64, dev_id voidptr, timeout_ns u64) i32 {
	if !smp_boot_context() { return pci_irq_deadlock }
	if timeout_ns > pci_irq_max_wait_ns { return pci_irq_invalid }
	pci_irq_lock.acquire()
	mut slot := pci_irq_lookup(handle) or {
		pci_irq_lock.release()
		return pci_irq_invalid
	}
	if slot.busy { pci_irq_lock.release(); return pci_irq_busy }
	if !slot.registered || slot.dev_id != dev_id {
		pci_irq_lock.release()
		return pci_irq_invalid
	}
	report := pci_irq_diagnostic_snapshot(slot)
	slot.busy = true
	slot.detaching = true
	slot.accepting = false
	status := pci_irq_source_disable(mut slot)
	if status != 0 {
		slot.busy = false
		slot.detaching = false
		pci_irq_lock.release()
		pci_irq_diagnostic_print(report, status)
		return status
	}
	pci_irq_lock.release()
	pci_irq_diagnostic_print(report, status)
	return pci_irq_wait(handle, timeout_ns, true)
}

@[export: 'vinix_linuxkpi_pci_msi_release']
fn pci_msi_release(handle u64) i32 {
	if !smp_boot_context() { return pci_irq_deadlock }
	pci_irq_lock.acquire()
	defer { pci_irq_lock.release() }
	mut slot := pci_irq_lookup(handle) or { return pci_irq_invalid }
	if slot.mode == .msix { return pci_irq_invalid }
	if slot.busy || slot.registered || slot.active != 0 || slot.accepting {
		return pci_irq_busy
	}
	if slot.transaction.has_snapshot() {
		status := slot.transaction.restore()
		if status != 0 { return status }
	}
	if slot.intx_touched {
		original := slot.original_intx_disabled
		status := pci_irq_set_intx_disabled(mut slot, original)
		if status != 0 { return status }
	}
	return pci_irq_discard_slot(mut slot)
}

// Revoke a callback after a failed hardware stop. The permanent dispatcher and
// vector remain owned; release still requires verified config restoration.
// A failed wait changes no callback ownership: the caller must not destroy it.
@[export: 'vinix_linuxkpi_pci_msi_quarantine_detach']
fn pci_msi_quarantine_detach(handle u64, dev_id voidptr, timeout_ns u64) i32 {
	if !smp_boot_context() { return pci_irq_deadlock }
	if timeout_ns > pci_irq_max_wait_ns { return pci_irq_invalid }
	pci_irq_lock.acquire()
	mut slot := pci_irq_lookup(handle) or {
		pci_irq_lock.release()
		return pci_irq_invalid
	}
	if slot.busy { pci_irq_lock.release(); return pci_irq_busy }
	if !slot.registered || slot.dev_id != dev_id {
		pci_irq_lock.release()
		return pci_irq_invalid
	}
	slot.accepting = false
	slot.busy = true
	slot.detaching = true
	pci_irq_lock.release()
	return pci_irq_wait(handle, timeout_ns, true)
}

