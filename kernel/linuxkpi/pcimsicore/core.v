// SPDX-License-Identifier: GPL-2.0-only
// Single-vector MSI configuration transactions.
//
// The register layout follows Linux 6.6.157 include/uapi/linux/pci_regs.h and
// drivers/pci/msi/msi.c. The caller owns the PCI function, serializes all
// configuration changes, and has checked that MSI-X is disabled. It must keep
// the callback context alive through restore(). This core neither allocates an
// interrupt vector nor makes an interrupt handler safe to destroy.
//
// prepare() never enables MSI. Install the handler before enable(). Before
// releasing the vector, disable the source and synchronize the native IRQ;
// disabling configuration alone does not drain an interrupt already in flight.
// Existing enabled MSI is refused: another owner's interrupt is not taken over.
module pcimsicore

pub const error_invalid = i32(-22)
pub const error_busy = i32(-16)
pub const error_io = i32(-5)

const enable_bit = u16(1)
const multiple_enable_mask = u16(0x70)
const address_64_bit = u16(0x80)
const per_vector_mask_bit = u16(0x100)

// Return zero or a negative errno. A write error may have taken effect: the
// caller must not infer unchanged hardware from a transport failure.
pub type ReadConfig = fn (context voidptr, offset u16, width u8) (u32, i32)
pub type WriteConfig = fn (context voidptr, offset u16, width u8, value u32) i32

pub struct Config {
pub:
	context voidptr
	read ReadConfig = unsafe { nil }
	write WriteConfig = unsafe { nil }
}

pub struct Message {
pub:
	address_low u32
	address_high u32
	data u16
}

pub enum Phase {
	empty
	prepared
	enabled
	disabled
	restored
	unknown
}

// This value is owned by one driver binding. Do not copy a live transaction or
// use it concurrently. Its saved register image belongs to its original
// callback context, so cleanup cannot accidentally use another device's I/O.
pub struct Transaction {
mut:
	io Config
	capability u16
	control u16
	address_low u32
	address_high u32
	data u16
	mask u32
	wide bool
	maskable bool
	have_snapshot bool
	current_phase Phase
	known_disabled bool
}

pub fn (tx &Transaction) phase() Phase {
	return tx.current_phase
}

pub fn (tx &Transaction) has_snapshot() bool {
	return tx.have_snapshot
}

// True only after a successful operation known to leave MSI disabled. This
// does not mean native handlers have drained or that restoration succeeded.
pub fn (tx &Transaction) irq_disabled() bool {
	return tx.known_disabled
}

fn transport_error(status i32) i32 {
	return if status < 0 { status } else { error_io }
}

fn valid_config(io Config) bool {
	return io.read != unsafe { nil } && io.write != unsafe { nil }
}

fn (tx &Transaction) data_offset() u16 {
	return tx.capability + if tx.wide { u16(12) } else { u16(8) }
}

fn (tx &Transaction) mask_offset() u16 {
	return tx.capability + if tx.wide { u16(16) } else { u16(12) }
}

fn (tx &Transaction) single_control() u16 {
	return tx.control & ~(enable_bit | multiple_enable_mask)
}

fn (mut tx Transaction) write_control(value u16) i32 {
	status := tx.io.write(tx.io.context, tx.capability + 2, 2, u32(value))
	if status != 0 {
		tx.known_disabled = false
		tx.current_phase = .unknown
		return transport_error(status)
	}
	tx.known_disabled = value & enable_bit == 0
	return 0
}

fn (mut tx Transaction) write_register(offset u16, width u8, value u32) i32 {
	status := tx.io.write(tx.io.context, offset, width, value)
	if status != 0 {
		tx.current_phase = .unknown
		return transport_error(status)
	}
	return 0
}

// Snapshot all writable MSI fields before the first write. Validate the full
// capability extent, including the read-only pending register when masking is
// present; neither that pending register nor PCI STATUS is ever written.
fn snapshot(io Config, capability u16) (Transaction, i32) {
	mut tx := Transaction{}
	if !valid_config(io) || capability < 0x40 || capability > 0xfc || capability & 3 != 0 {
		return tx, error_invalid
	}
	header, header_status := io.read(io.context, capability, 2)
	if header_status != 0 { return tx, transport_error(header_status) }
	if u8(header) != 0x05 { return tx, error_invalid }
	raw_control, control_status := io.read(io.context, capability + 2, 2)
	if control_status != 0 { return tx, transport_error(control_status) }
	control := u16(raw_control)
	if control & enable_bit != 0 { return tx, error_busy }
	// PCI MSI permits 1, 2, 4, 8, 16 or 32 messages. Encodings 6 and 7
	// are reserved, and MME cannot exceed the supported MMC value.
	capable := (control >> 1) & 7
	selected := (control >> 4) & 7
	if capable > 5 || selected > capable { return tx, error_invalid }
	wide := control & address_64_bit != 0
	maskable := control & per_vector_mask_bit != 0
	length := if maskable {
		if wide { u16(24) } else { u16(20) }
	} else {
		if wide { u16(14) } else { u16(10) }
	}
	if capability > u16(256) - length { return tx, error_invalid }
	low, low_status := io.read(io.context, capability + 4, 4)
	if low_status != 0 { return tx, transport_error(low_status) }
	mut high := u32(0)
	if wide {
		value, status := io.read(io.context, capability + 8, 4)
		if status != 0 { return tx, transport_error(status) }
		high = value
	}
	data_offset := capability + if wide { u16(12) } else { u16(8) }
	data, data_status := io.read(io.context, data_offset, 2)
	if data_status != 0 { return tx, transport_error(data_status) }
	mut mask := u32(0)
	if maskable {
		mask_offset := capability + if wide { u16(16) } else { u16(12) }
		value, status := io.read(io.context, mask_offset, 4)
		if status != 0 { return tx, transport_error(status) }
		mask = value
	}
	tx = Transaction{
		io: io
		capability: capability
		control: control
		address_low: low
		address_high: high
		data: u16(data)
		mask: mask
		wide: wide
		maskable: maskable
		have_snapshot: true
		known_disabled: true
	}
	return tx, 0
}

// Program a single MSI message with MSI disabled and, where available, vector
// zero masked. Other vectors' mask bits are preserved. Message address low bits
// 1:0 are reserved by PCI; destination/vector policy belongs to the IRQ backend.
pub fn prepare(io Config, capability u16, message Message) (Transaction, i32) {
	if message.address_low & 3 != 0 {
		return Transaction{}, error_invalid
	}
	mut tx, status := snapshot(io, capability)
	if status != 0 { return tx, status }
	if !tx.wide && message.address_high != 0 {
		return Transaction{}, error_invalid
	}
	result := tx.program(message)
	if result != 0 {
		// Retain the snapshot even when rollback fails. The phase explicitly
		// distinguishes verified-by-transport restoration from unknown state.
		rollback := tx.restore()
		if rollback != 0 { return tx, rollback }
		return tx, result
	}
	tx.current_phase = .prepared
	return tx, 0
}

fn (mut tx Transaction) program(message Message) i32 {
	mut status := tx.write_control(tx.single_control())
	if status != 0 { return status }
	if tx.maskable {
		status = tx.write_register(tx.mask_offset(), 4, tx.mask | 1)
		if status != 0 { return status }
	}
	status = tx.write_register(tx.capability + 4, 4, message.address_low)
	if status != 0 { return status }
	if tx.wide {
		status = tx.write_register(tx.capability + 8, 4, message.address_high)
		if status != 0 { return status }
	}
	return tx.write_register(tx.data_offset(), 2, u32(message.data))
}

// Enable only a completely prepared message, after the caller has installed a
// live native dispatcher. On failure, restore() attempts the saved disabled
// configuration; an unsuccessful rollback leaves phase() == unknown.
pub fn (mut tx Transaction) enable() i32 {
	if !tx.have_snapshot { return error_invalid }
	if tx.current_phase == .enabled { return 0 }
	if tx.current_phase != .prepared && tx.current_phase != .disabled {
		return error_invalid
	}
	mut status := i32(0)
	if tx.maskable {
		status = tx.write_register(tx.mask_offset(), 4, tx.mask & ~u32(1))
	}
	if status == 0 {
		status = tx.write_control(tx.single_control() | enable_bit)
	}
	if status != 0 {
		rollback := tx.restore()
		if rollback != 0 { return rollback }
		return status
	}
	tx.current_phase = .enabled
	return 0
}

// Stop new MSI generation. A failed transport does not prove the source is
// disabled. The native owner must retain its dispatcher until this succeeds
// (or device removal is otherwise established) and pending handlers drain.
pub fn (mut tx Transaction) disable() i32 {
	if !tx.have_snapshot { return error_invalid }
	if tx.current_phase == .restored || tx.current_phase == .prepared || tx.current_phase == .disabled {
		return 0
	}
	status := tx.write_control(tx.single_control())
	if status != 0 { return status }
	// An unknown message is not safe to re-enable merely because stopping it
	// succeeded. Keep the unknown phase until the original image is restored.
	if tx.current_phase != .unknown { tx.current_phase = .disabled }
	return 0
}

// Restore exactly the saved writable registers, always with MSI disabled.
// Abort on a write error, retain the snapshot, and never claim restoration.
// A later retry can complete it once configuration transport is available.
pub fn (mut tx Transaction) restore() i32 {
	if !tx.have_snapshot { return error_invalid }
	if tx.current_phase == .restored { return 0 }
	tx.current_phase = .unknown
	mut status := tx.write_control(tx.control & ~enable_bit)
	if status != 0 { return status }
	status = tx.write_register(tx.capability + 4, 4, tx.address_low)
	if status != 0 { return status }
	if tx.wide {
		status = tx.write_register(tx.capability + 8, 4, tx.address_high)
		if status != 0 { return status }
	}
	status = tx.write_register(tx.data_offset(), 2, u32(tx.data))
	if status != 0 { return status }
	if tx.maskable {
		status = tx.write_register(tx.mask_offset(), 4, tx.mask)
		if status != 0 { return status }
	}
	status = tx.write_control(tx.control)
	if status != 0 { return status }
	tx.current_phase = .restored
	return 0
}
