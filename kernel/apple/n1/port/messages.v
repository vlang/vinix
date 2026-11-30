// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The message-signalled interrupts of the N1, which nobody takes as interrupts: each
// function writes its own into a page of memory that is kept for it. The driver polls,
// but no N1 is known to run with its messages off. This is how Linux ran the one of the
// T8142 that had no MSI controller (centauri_pci.c and centauri_ipc.c of that driver,
// GPL-2.0-only): the same data, one message for Control until the firmware runs and 32
// for each function after.
//
// To the port they are ordinary writes, which go through the DART like any other. Its
// own way of taking messages stays off: the reset table leaves it without an address and
// disabled (pcie-apple.c), and the pages are away from the address that the tree says it
// is given otherwise (msi-address, 0xfffff000).
module port

// Behind all that is given out, so in a table of their own.
pub const message_first = dma_end
pub const message_end = message_first + u64(functions) * dma_page

const message_data = u16(0xa5a0)
const message_data_step = u16(0x100)
const messages_32 = u16(5)

const msi_flags = u64(0x02)
const msi_address_low = u64(0x04)
const msi_address_high = u64(0x08)
const msi_data = u64(0x0c)
const msi_enable = u16(0x0001)
const msi_count = u16(0x0070)

const port_msiaddr = u64(0x16c)
const port_msiaddr_high = u64(0x170)

// Where a function's messages go, as it and as memory has it.
pub fn message_address(function int) u64 {
	return message_first + u64(function) * dma_page
}

fn (p &Port) messages_valid() bool {
	b := unsafe { &p.board }
	return b.messages != unsafe { nil } && u64(b.messages) & 3 == 0 && b.messages_address != 0
		&& b.messages_address & (dma_page - 1) == 0 && !taken_for_memory(b.doorbell)
}

// An address of the port's doorbell that would take what is meant for memory.
fn taken_for_memory(doorbell u64) bool {
	page := doorbell & ~(dma_page - 1)
	return page >= dma_first && page < message_end
}

// All three pages, before any stream translates.
fn (mut p Port) map_messages() bool {
	for function in 0 .. functions {
		if !p.install(message_address(function), p.board.messages_address + u64(function) * dma_page) {
			return p.fail('the pages for messages', 0, u32(message_address(function)))
		}
	}
	return true
}

// Whether the port itself takes no messages, or could take ours.
fn (mut p Port) doorbell_apart() bool {
	ctl := p.ctl()
	doorbell := u64(p.read32(ctl + port_msiaddr)) | u64(p.read32(ctl + port_msiaddr_high)) << 32
	if taken_for_memory(doorbell) {
		return p.fail("the port's doorbell is where memory is", ctl + port_msiaddr, u32(doorbell))
	}
	return p.expect('the port takes messages itself', ctl + port_msicfg, 1, 0)
}

// 16 bits, and required back under a mask.
fn (mut p Port) put16(what string, address u64, value u16, mask u16) bool {
	p.write16(address, value)
	got := p.read16(address)
	if got & mask != value & mask {
		return p.fail(what, address, got)
	}
	return true
}

// Tell a function where its messages go, and that it may send two to the power of
// `count`. Its stream translates and its page is mapped by then.
fn (mut p Port) set_messages(function int, count u16) bool {
	p.stage = .messages
	mut f := unsafe { &p.function[function] }
	msi := p.config(function) + f.msi
	address := message_address(function)
	if !f.attached || !p.doorbell_apart() {
		return p.fail('a function without a way for its messages', msi, 0)
	}
	flags := p.read16(msi + msi_flags)
	if !(p.put('address of messages', msi + msi_address_low, u32(address), 0xffffffff)
		&& p.put('address of messages', msi + msi_address_high, u32(address >> 32), 0xffffffff)
		&& p.put16('data of messages', msi + msi_data, message_data +
			u16(function) * message_data_step, 0xffff)
		&& p.put16('messages', msi + msi_flags, (flags & ~msi_count) | (count << 4) | msi_enable,
			msi_count | msi_enable)) {
		return false
	}
	f.message_count = count
	f.signals = true
	return true
}

// Off, if they are on.
fn (mut p Port) silence(function int) {
	address := p.config(function) + p.function[function].msi + msi_flags
	flags := p.read16(address)
	if flags & msi_enable != 0 {
		p.write16(address, flags & ~msi_enable)
	}
}

// As they were, for a function that has lost them: pci_restore_msi_state().
fn (mut p Port) restore_messages(function int) bool {
	address := p.config(function) + p.function[function].msi + msi_flags
	p.write16(address, p.read16(address) & ~msi_enable)
	return p.set_messages(function, p.function[function].message_count)
}

// For diagnostics: the last word a function wrote into its page, 0 if it never did.
pub fn (p &Port) last_message(function int) u32 {
	if p.board.messages == unsafe { nil } || function < 0 || function >= functions {
		return 0
	}
	p.hw.barrier(p.hw.context)
	return unsafe { *(&u32(&u8(p.board.messages) + u64(function) * dma_page)) }
}
