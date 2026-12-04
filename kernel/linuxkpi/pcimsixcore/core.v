// SPDX-License-Identifier: GPL-2.0-only
// Bounded MSI-X configuration/table transactions. The native owner supplies
// checked config and mapped-table access, serializes every operation, and
// retains that ownership until restore succeeds and native IRQs have drained.
module pcimsixcore

pub const max_vectors = 3
pub const max_table_entries = 8
pub const error_invalid = i32(-22)
pub const error_busy = i32(-16)
pub const error_io = i32(-5)
pub const error_unsupported = i32(-95)

const enable_bit = u16(0x8000)
const function_mask_bit = u16(0x4000)
const table_size_mask = u16(0x07ff)
const vector_mask_bit = u32(1)

pub type ReadConfig = fn (voidptr, u16, u8) (u32, i32)
pub type WriteConfig = fn (voidptr, u16, u8, u32) i32
pub type ReadTable = fn (voidptr, u32) (u32, i32)
pub type WriteTable = fn (voidptr, u32, u32) i32

pub struct Config {
pub:
	context voidptr
	read    ReadConfig  = unsafe { nil }
	write   WriteConfig = unsafe { nil }
}

// Offsets are byte offsets from the start of the MSI-X table, not the BAR.
// The owner validates the BIR, table/PBA extents and BAR identity before mapping
// the table. Accesses must be ordered 32-bit MMIO; PBA is never written here.
pub struct Table {
pub:
	context voidptr
	read    ReadTable  = unsafe { nil }
	write   WriteTable = unsafe { nil }
}

pub struct Message {
pub:
	address_low  u32
	address_high u32
	data         u32
}

pub struct Request {
pub:
	table_index u16
	message     Message
}

struct Entry {
	address_low  u32
	address_high u32
	data         u32
	control      u32
}

pub enum Phase {
	empty
	prepared
	enabled
	disabled
	restored
	unknown
}

// Stable owned value, with no allocation or waiting. A live transaction must
// not be copied or used concurrently. Eight entries cover the admitted table
// profile while bounding snapshots and every rollback attempt.
pub struct Transaction {
mut:
	io             Config
	table          Table
	capability     u16
	control        u16
	table_entries  u16
	requested      u16
	entries        [max_table_entries]Entry
	known_masks    u16
	masked         u16
	have_snapshot  bool
	known_disabled bool
	current_phase  Phase
}

pub fn (tx &Transaction) phase() Phase { return tx.current_phase }

pub fn (tx &Transaction) has_snapshot() bool { return tx.have_snapshot }

pub fn (tx &Transaction) table_count() u16 {
	return if tx.have_snapshot { tx.table_entries } else { u16(0) }
}

// Quiescence is not a restoration proof. An unknown transaction can have a
// verified function/vector mask but must retain its table owner for restore.
pub fn (tx &Transaction) irq_disabled() bool { return tx.known_disabled }

pub fn (tx &Transaction) vector_masked(index u16) bool {
	if !tx.have_snapshot || index >= tx.table_entries { return false }
	bit := u16(1) << index
	return tx.known_masks & bit != 0 && tx.masked & bit != 0
}

fn transport_error(status i32) i32 {
	return if status < 0 { status } else { error_io }
}

fn valid_transport(io Config, table Table) bool {
	return io.read != unsafe { nil } && io.write != unsafe { nil }
		&& table.read != unsafe { nil } && table.write != unsafe { nil }
}

fn request_mask(requests [max_vectors]Request, count u16) (u16, i32) {
	if count == 0 || count > max_vectors { return 0, error_invalid }
	mut mask := u16(0)
	for i in 0 .. int(count) {
		request := unsafe { requests[i] }
		if request.table_index >= max_table_entries || request.message.address_low & 3 != 0 {
			return 0, error_invalid
		}
		bit := u16(1) << request.table_index
		if mask & bit != 0 { return 0, error_invalid }
		mask |= bit
	}
	return mask, 0
}

fn snapshot(io Config, table Table, capability u16, requested u16) (Transaction, i32) {
	if !valid_transport(io, table) || capability < 0x40 || capability > 0xf4
		|| capability & 3 != 0 {
		return Transaction{}, error_invalid
	}
	header, header_status := io.read(io.context, capability, 2)
	if header_status != 0 { return Transaction{}, transport_error(header_status) }
	if u8(header) != 0x11 { return Transaction{}, error_invalid }
	raw_control, status := io.read(io.context, capability + 2, 2)
	if status != 0 { return Transaction{}, transport_error(status) }
	control := u16(raw_control)
	if control & enable_bit != 0 { return Transaction{}, error_busy }
	count := (control & table_size_mask) + 1
	if count > max_table_entries { return Transaction{}, error_unsupported }
	if requested & ~((u16(1) << count) - 1) != 0 { return Transaction{}, error_invalid }
	mut tx := Transaction{
		io:             io
		table:          table
		capability:     capability
		control:        control
		table_entries:  count
		requested:      requested
		known_disabled: true
	}
	// Complete the snapshot before the first write. A failed read retains no
	// partial transaction because hardware has not been changed.
	for i in 0 .. int(count) {
		offset := u32(i) * 16
		low, low_status := table.read(table.context, offset)
		if low_status != 0 { return Transaction{}, transport_error(low_status) }
		high, high_status := table.read(table.context, offset + 4)
		if high_status != 0 { return Transaction{}, transport_error(high_status) }
		data, data_status := table.read(table.context, offset + 8)
		if data_status != 0 { return Transaction{}, transport_error(data_status) }
		mask, mask_status := table.read(table.context, offset + 12)
		if mask_status != 0 { return Transaction{}, transport_error(mask_status) }
		unsafe { tx.entries[i] = Entry{low, high, data, mask} }
		bit := u16(1) << u16(i)
		tx.known_masks |= bit
		if mask & vector_mask_bit != 0 { tx.masked |= bit }
	}
	tx.have_snapshot = true
	return tx, 0
}

fn (mut tx Transaction) write_control(value u16) i32 {
	// A failed write may have taken effect. Only its successful readback
	// establishes whether the function can currently generate interrupts.
	tx.known_disabled = false
	status := tx.io.write(tx.io.context, tx.capability + 2, 2, u32(value))
	if status != 0 {
		tx.current_phase = .unknown
		return transport_error(status)
	}
	actual, read_status := tx.io.read(tx.io.context, tx.capability + 2, 2)
	if read_status != 0 || u16(actual) != value {
		tx.current_phase = .unknown
		return if read_status != 0 { transport_error(read_status) } else { error_io }
	}
	tx.known_disabled = value & enable_bit == 0 || value & function_mask_bit != 0
	return 0
}

fn (mut tx Transaction) write_entry(index u16, word u16, value u32) i32 {
	bit := u16(1) << index
	if word == 3 { tx.known_masks &= ~bit }
	offset := u32(index) * 16 + u32(word) * 4
	status := tx.table.write(tx.table.context, offset, value)
	if status != 0 {
		tx.current_phase = .unknown
		return transport_error(status)
	}
	actual, read_status := tx.table.read(tx.table.context, offset)
	if read_status != 0 || actual != value {
		tx.current_phase = .unknown
		return if read_status != 0 { transport_error(read_status) } else { error_io }
	}
	if word == 3 {
		tx.known_masks |= bit
		if value & vector_mask_bit != 0 {
			tx.masked |= bit
		} else {
			tx.masked &= ~bit
		}
	}
	return 0
}

fn (tx &Transaction) masked_control() u16 {
	return (tx.control | function_mask_bit) & ~enable_bit
}

fn (mut tx Transaction) mask_table() i32 {
	for i in 0 .. int(tx.table_entries) {
		entry := unsafe { tx.entries[i] }
		status := tx.write_entry(u16(i), 3, entry.control | vector_mask_bit)
		if status != 0 { return status }
	}
	return 0
}

fn (mut tx Transaction) program(requests [max_vectors]Request, count u16) i32 {
	mut status := tx.write_control(tx.masked_control())
	if status != 0 { return status }
	status = tx.mask_table()
	if status != 0 { return status }
	for i in 0 .. int(count) {
		request := unsafe { requests[i] }
		status = tx.write_entry(request.table_index, 0, request.message.address_low)
		if status != 0 { return status }
		status = tx.write_entry(request.table_index, 1, request.message.address_high)
		if status != 0 { return status }
		status = tx.write_entry(request.table_index, 2, request.message.data)
		if status != 0 { return status }
	}
	return 0
}

// MSI must be disabled and the PCI function exclusively owned by the caller.
// Every advertised table entry is masked, including unrequested entries, so
// enabling the function cannot expose a stale firmware message.
// The transaction lives in caller-owned storage from the first hardware write.
// Never replace an existing snapshot; only its owner can restore and retire it.
pub fn prepare(mut tx Transaction, io Config, table Table, capability u16,
	requests [max_vectors]Request, count u16) i32 {
	if tx.have_snapshot || tx.current_phase != .empty { return error_busy }
	requested, validation := request_mask(requests, count)
	if validation != 0 { return validation }
	initial, status := snapshot(io, table, capability, requested)
	if status != 0 { return status }
	tx = initial
	result := tx.program(requests, count)
	if result != 0 {
		rollback := tx.restore()
		return if rollback != 0 { rollback } else { result }
	}
	tx.current_phase = .prepared
	return 0
}

// Enable only the function. Each vector remains masked until its own native
// callback is installed and the owner explicitly calls unmask(table_index).
pub fn (mut tx Transaction) enable() i32 {
	if !tx.have_snapshot { return error_invalid }
	if tx.current_phase == .enabled { return 0 }
	if tx.current_phase != .prepared && tx.current_phase != .disabled { return error_invalid }
	status := tx.write_control((tx.control | enable_bit) & ~function_mask_bit)
	if status != 0 {
		rollback := tx.restore()
		return if rollback != 0 { rollback } else { status }
	}
	tx.current_phase = .enabled
	return 0
}

fn (tx &Transaction) requested_entry(index u16) bool {
	return tx.have_snapshot && index < tx.table_entries && tx.requested & (u16(1) << index) != 0
}

pub fn (mut tx Transaction) mask(index u16) i32 {
	if !tx.requested_entry(index) || tx.current_phase == .restored { return error_invalid }
	if tx.vector_masked(index) { return 0 }
	entry := unsafe { tx.entries[int(index)] }
	return tx.write_entry(index, 3, entry.control | vector_mask_bit)
}

pub fn (mut tx Transaction) unmask(index u16) i32 {
	if !tx.requested_entry(index) || tx.current_phase != .enabled { return error_invalid }
	entry := unsafe { tx.entries[int(index)] }
	return tx.write_entry(index, 3, entry.control & ~vector_mask_bit)
}

// Group disable stops generation, but does not drain native callbacks. An
// unknown message stays unknown even after a verified disable or vector mask.
pub fn (mut tx Transaction) disable() i32 {
	if !tx.have_snapshot { return error_invalid }
	if tx.known_disabled { return 0 }
	unknown := tx.current_phase == .unknown
	status := tx.write_control(tx.masked_control())
	if status != 0 { return status }
	if !unknown { tx.current_phase = .disabled }
	return 0
}

// The native owner masks and synchronizes every callback before releasing
// its vectors. Restore never writes PBA or the table/PBA BAR descriptors.
// A failed write/readback retains the complete snapshot for a checked retry.
pub fn (mut tx Transaction) restore() i32 {
	if !tx.have_snapshot { return error_invalid }
	if tx.current_phase == .restored { return 0 }
	tx.current_phase = .unknown
	mut status := tx.write_control(tx.masked_control())
	if status != 0 { return status }
	status = tx.mask_table()
	if status != 0 { return status }
	for i in 0 .. int(tx.table_entries) {
		entry := unsafe { tx.entries[i] }
		status = tx.write_entry(u16(i), 0, entry.address_low)
		if status != 0 { return status }
		status = tx.write_entry(u16(i), 1, entry.address_high)
		if status != 0 { return status }
		status = tx.write_entry(u16(i), 2, entry.data)
		if status != 0 { return status }
		status = tx.write_entry(u16(i), 3, entry.control)
		if status != 0 { return status }
	}
	status = tx.write_control(tx.control)
	if status != 0 { return status }
	tx.current_phase = .restored
	return 0
}
