// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// From a chip that has nothing but its boot ROM to a radio that takes commands. The ROM
// is given the firmware image and starts Control's boot loader from it; the link is
// taken down and up, after which the three functions are there; Control's firmware is
// told of the memory it and the others page to, and starts Alpha's.
//
// After n1-centauri_pci.c (centauri_t6050_rom_boot and the boot worker's phases) and
// n1-centauri_ipc.c of the Linux driver; message_page() after n1g-centauri_pci.c and
// n1g-centauri_ipc.c, the driver of the N1 of the T8142.
module radio

import apple.n1.bus

const vendor_apple = u32(0x106b)
const device_alpha = u32(0x1902)
const device_beta = u32(0x1903)

// Control's BAR.
const control_stage = u32(0x8000)
const control_image_size = u32(0x803c)
const control_image_response = u32(0x8040)
const control_descriptor = u32(0x8044)
const control_descriptor_size = u32(0x804c)
const control_ipc_status = u32(0x8050)
const control_ipc_context = u32(0x8054)
const control_second_tag = u32(0x8074)
const control_platform = u32(0x807c)
const control_bell = u32(0x9000) // one per ring, four bytes apart; the ROM's is the first
const control_start = u32(0x9070)
const control_ipc = u32(0x907c)

// Alpha's.
const alpha_exec = u32(0x8)
const alpha_ipc_status = u32(0xc)
const alpha_ipc_context = u32(0x10)
const alpha_window = u32(0x18)
const alpha_window_size = u32(0x20)
const alpha_ipc = u32(0x1028)

// Configuration space: the memory a function's firmware pages to.
const config_swap = u32(0xf88)
const config_swap_size = u32(0xf90)

const exec_rom = u32(0)
const exec_loader = u32(1) // after the link came back
const exec_running = u32(2)
const exec_failed = u32(3)
const exec_waiting = u32(4) // for the link to be taken down

const page = u64(0x4000)
const image_limit = u64(0x4000000)
const address_limit = u64(1) << 40

const tag_ftab = u32(0x62617466) // "ftab"
const tag_second = u32(0x62746632) // "2ftb"
const tag_swap_control = u32(0x6377736d) // "mswc"
const tag_swap_alpha = u32(0x7777736d) // "msww"
const tag_swap_beta = u32(0x6277736d) // "mswb"

pub fn stage_name(stage u32) &char {
	return match stage {
		0 { c'not started' }
		1 { c'looking for the ROM' }
		2 { c'memory for the image' }
		3 { c'the ROM taking the image' }
		4 { c'the ROM starting the loader' }
		5 { c'taking the link down and up' }
		6 { c'the loader on the new link' }
		7 { c'the three functions' }
		8 { c'memory for the firmware' }
		9 { c'starting the firmware of Control' }
		10 { c'greeting Control' }
		11 { c'giving the functions their memory' }
		12 { c'the rings of Control' }
		13 { c'the firmware of Alpha' }
		14 { c'greeting Alpha' }
		15 { c'the command rings' }
		16 { c'the interface' }
		17 { c'channels and capabilities' }
		18 { c'the data rings' }
		19 { c'running' }
		else { c'unknown' }
	}
}

fn (mut r Radio) reach(stage u32) {
	r.stage = stage
	for i in 0 .. 3 {
		r.details[i] = 0
	}
}

fn (mut r Radio) note(a u32, b u32, c u32) {
	r.details[0] = a
	r.details[1] = b
	r.details[2] = c
}

@[inline]
fn (r &Radio) read32(function int, offset u32) u32 {
	return r.hw.read32(r.hw.context, function, offset)
}

@[inline]
fn (r &Radio) write32(function int, offset u32, value u32) {
	r.hw.write32(r.hw.context, function, offset, value)
}

@[inline]
fn (r &Radio) barrier() {
	r.hw.barrier(r.hw.context)
}

@[inline]
fn (r &Radio) now() u64 {
	return r.hw.now_us(r.hw.context)
}

@[inline]
fn (r &Radio) pause(us u32) {
	r.hw.wait_us(r.hw.context, us)
}

// Memory for a function, which can take it at 40 bits of address. The size is 0 if there
// is none.
fn (r &Radio) allocate(function int, size u64) bus.Memory {
	m := r.hw.allocate(r.hw.context, function, align(size, page))
	if m.cpu == unsafe { nil } || m.size < size || m.address & (page - 1) != 0
		|| m.address >= address_limit || m.size > address_limit - m.address {
		return bus.Memory{}
	}
	return m
}

// Waits until a register is `want`. It is over, and failed, when the register is `bad`
// or, with `first`, anything else but zero, or when the function is gone from the bus.
fn (mut r Radio) expect(function int, offset u32, want u32, bad u32, first bool, step u32, limit u32) i32 {
	end := r.now() + limit
	mut turns := limit / step + 100
	for {
		value := r.read32(function, offset)
		if value == want {
			return 0
		}
		r.note(offset, value, want)
		if value == bad || value == ~u32(0) || (first && value != 0) {
			return err_io
		}
		// The clock may stand still.
		if r.now() >= end || turns == 0 {
			return err_timeout
		}
		turns--
		r.pause(step)
	}
	return err_timeout
}

// An entry of a firmware table ("ftab"): where it is and how long. The table may be one
// the chip can write to, so each word of it is read once. 0, 0 if there is none or it
// is not inside `size` bytes.
fn table_entry(table &u8, size u64, tag u32) (u32, u32) {
	if size < 0x30 || peek32(table, 0x24) != tag_ftab {
		return 0, 0
	}
	count := peek32(table, 0x28)
	if count == 0 || count > 256 || 0x30 + u64(count) * 16 > size {
		return 0, 0
	}
	for i in u32(0) .. count {
		at := 0x30 + 16 * i
		if peek32(table, at) != tag {
			continue
		}
		offset := peek32(table, at + 4)
		length := peek32(table, at + 8)
		if offset < 0x30 + count * 16 || length == 0 || u64(offset) + length > size {
			return 0, 0
		}
		return offset, length
	}
	return 0, 0
}

// What the second table of the image says the firmware needs of memory, or 0: the table
// itself, and everything it places.
fn second_table_needs(table &u8, length u32) u32 {
	if length < 0x30 || get32(table, 0x24) != tag_ftab {
		return 0
	}
	count := get32(table, 0x28)
	if count == 0 || count > 256 || 0x30 + 16 * count != length {
		return 0
	}
	mut needs := length
	for i in u32(0) .. count {
		end := u64(get32(table, 0x34 + i * 16)) + get32(table, 0x38 + i * 16)
		if end > image_limit {
			return 0
		}
		if end > needs {
			needs = u32(end)
		}
	}
	return needs
}

// An image this chip could start: a table, the ticket that makes it this machine's, and
// the second table. Looked at before the chip is told anything, for what comes after can
// be done once only.
fn image_valid(image &u8, size u64) bool {
	if image == unsafe { nil } || size < 0x30 || size > image_limit
		|| !same(unsafe { image + 0x20 }, &u8(c'rkosftab'), 8) {
		return false
	}
	ticket := u64(get32(image, 0x10))
	length := u64(get32(image, 0x14))
	if ticket < 0x30 || length == 0 || ticket + length > size {
		return false
	}
	offset, second := table_entry(image, size, tag_second)
	return second != 0 && second_table_needs(unsafe { image + offset }, second) != 0
}

// Starts the chip from the firmware image (kept by the caller, read only before this
// returns). An image that cannot be one is refused with err_invalid and may be followed
// by another; otherwise there is one attempt. May take half a minute.
pub fn (mut r Radio) boot(image &u8, size u64, platform u32) i32 {
	if r.phase != state_chip || r.attempted || r.stopped {
		return err_again
	}
	if !image_valid(image, size) || r.mac[0] & 1 != 0
		|| (r.mac[0] | r.mac[1] | r.mac[2] | r.mac[3] | r.mac[4] | r.mac[5]) == 0 {
		return err_invalid
	}
	r.attempted = true
	r.phase = state_booting
	mut result := r.rom_boot(image, size, platform)
	if result == 0 {
		result = r.start_control(image, size)
	}
	if result == 0 {
		result = r.start_alpha()
	}
	if result == 0 {
		result = r.start_radio()
	}
	if result != 0 {
		// What went wrong first may have been said already.
		r.fault(r.public(result))
		return r.failure
	}
	r.reach(19)
	r.radio_on = true
	r.phase = state_ready
	return 0
}

fn (mut r Radio) master(function int) i32 {
	if !r.hw.master(r.hw.context, function, true) {
		r.note(u32(function), 0, 0)
		return err_io
	}
	r.mastered[function] = true
	return 0
}

// Interrupts are not used, and by default the message signalled ones of the functions
// stay off. The Linux driver for the T8142's N1, which began by polling as well, turned
// them on all the same and pointed them at a page of memory. Whether a firmware that
// finds them off does something else is not known, so that this can be done too.
fn (mut r Radio) message_page(function int, vectors u32) i32 {
	if !r.message_pages {
		return 0
	}
	mut at := r.hw.config_read32(r.hw.context, function, 0x34) & 0xfc
	for _ in 0 .. 48 {
		if at < 0x40 {
			break
		}
		head := r.hw.config_read32(r.hw.context, function, at)
		if head & 0xff != 5 {
			at = (head >> 8) & 0xfc
			continue
		}
		if head & 0x800000 == 0 {
			return err_unsupported
		}
		if r.pages[function].size == 0 {
			r.pages[function] = r.allocate(function, page)
			if r.pages[function].size == 0 {
				return err_again
			}
		}
		r.hw.config_write32(r.hw.context, function, at + 4, low(r.pages[function].address))
		r.hw.config_write32(r.hw.context, function, at + 8, high(r.pages[function].address))
		r.hw.config_write32(r.hw.context, function, at + 12, 0xa5a0 + 0x100 * u32(function))
		r.hw.config_write32(r.hw.context, function, at, (head & ~u32(0x700000)) | vectors << 20 | 0x10000)
		return 0
	}
	return err_unsupported
}

fn (mut r Radio) descriptor_registers() {
	r.write32(bus.control, control_descriptor, low(r.descriptor.address))
	r.write32(bus.control, control_descriptor + 4, high(r.descriptor.address))
	r.write32(bus.control, control_descriptor_size, 0x20)
}

// The ROM is given the image and starts the loader in it.
fn (mut r Radio) rom_boot(image &u8, size u64, platform u32) i32 {
	r.reach(1)
	identity := r.hw.config_read32(r.hw.context, bus.control, 0)
	r.device_id = identity >> 16
	if identity & 0xffff != vendor_apple || (r.device_id != 0x1900 && r.device_id != 0x1901) {
		r.note(identity, 0, 0)
		return err_unsupported
	}
	stage := r.read32(bus.control, control_stage)
	if stage != exec_rom {
		// Something started it already, with memory that is not ours to take over.
		r.note(control_stage, stage, exec_rom)
		return err_io
	}
	r.reach(2)
	r.firmware = r.allocate(bus.control, size)
	r.descriptor = r.allocate(bus.control, page)
	if r.firmware.size == 0 || r.descriptor.size == 0 {
		r.note(low(size), 0, 0)
		return err_again
	}
	table := &u8(r.descriptor.cpu)
	unsafe { C.memcpy(r.firmware.cpu, voidptr(image), size) }
	put64(table, 0, r.firmware.address)
	put32(table, 8, u32(align(size, 0x1000)))
	mut result := r.message_page(bus.control, 0)
	if result != 0 {
		return result
	}
	r.reach(3)
	result = r.master(bus.control)
	if result != 0 {
		return result
	}
	r.write32(bus.control, control_platform, platform)
	r.write32(bus.control, control_image_size, 0)
	r.descriptor_registers()
	r.barrier()
	r.write32(bus.control, control_bell, 1)
	result = r.expect(bus.control, control_image_response, 1, ~u32(0), true, 20000, 20000000)
	if result != 0 {
		return result
	}
	r.reach(4)
	return r.loader_started()
}

// The stage after the ROM: the loader that waits for the link to be taken down, or, if
// the link need not be, the one that goes on by itself.
fn (mut r Radio) loader_started() i32 {
	// Anything else but zero is another stage than the one it should come to.
	result := r.expect(bus.control, control_stage, exec_waiting, ~u32(0), true, 20000, 20000000)
	if result != 0 {
		return result
	}
	r.say(c'n1: the boot ROM has started the loader\n', 0, 0, 0)
	stage := r.read32(bus.control, control_stage)
	if stage == exec_loader {
		return 0
	}
	r.reach(5)
	if stage != exec_waiting {
		r.note(control_stage, stage, exec_waiting)
		return err_io
	}
	// What it has outstanding must end before the link goes.
	if !r.hw.master(r.hw.context, bus.control, false) {
		return err_io
	}
	r.mastered[bus.control] = false
	code := r.hw.cycle(r.hw.context)
	if code != 0 {
		r.note(u32(code), 0, 0)
		return err_io
	}
	return 0
}

fn (mut r Radio) start_control(image &u8, size u64) i32 {
	r.reach(6)
	mut result := r.master(bus.control)
	if result != 0 {
		return result
	}
	result = r.expect(bus.control, control_stage, exec_loader, exec_failed, false, 1000, 1000000)
	if result != 0 {
		return result
	}
	r.reach(7)
	code := r.hw.enumerate(r.hw.context)
	if code != 0 {
		r.note(u32(code), 0, 0)
		return err_io
	}
	for function in 0 .. 3 {
		identity := r.hw.config_read32(r.hw.context, function, 0)
		wanted := if function == bus.alpha { device_alpha } else { device_beta }
		if identity & 0xffff != vendor_apple || (function != bus.control && identity >> 16 != wanted) {
			r.note(u32(function), identity, 0)
			return err_unsupported
		}
		result = r.message_page(function, 5)
		if result == 0 {
			result = r.master(function)
		}
		if result != 0 {
			return result
		}
	}
	r.reach(8)
	offset, length := table_entry(image, size, tag_second)
	needs := second_table_needs(unsafe { image + offset }, length)
	if length == 0 || needs == 0 {
		return err_invalid
	}
	r.secondary = r.allocate(bus.control, needs)
	if r.secondary.size == 0 {
		r.note(needs, 0, 0)
		return err_again
	}
	unsafe { C.memcpy(r.secondary.cpu, voidptr(image + offset), length) }
	r.barrier()
	r.give_memory(bus.control, r.secondary.address, needs)
	if !r.make_context(bus.control, 13, 1, 0, 0) {
		return err_again
	}
	r.reach(9)
	r.descriptor_registers()
	r.write32(bus.control, control_second_tag, tag_second)
	r.barrier()
	r.write32(bus.control, control_start, 1)
	result = r.expect(bus.control, control_stage, exec_running, exec_failed, false, 100, 3000000)
	if result != 0 {
		return result
	}
	r.reach(10)
	result = r.greet(bus.control, r.control.page.address, control_ipc_status, control_ipc_context, control_ipc)
	if result != 0 {
		return result
	}
	r.say(c'n1: the firmware of Control runs\n', 0, 0, 0)
	r.reach(11)
	result = r.hand_over(bus.control, tag_swap_control, needs)
	if result == 0 {
		result = r.hand_over(bus.beta, tag_swap_beta, needs)
	}
	if result == 0 {
		result = r.hand_over(bus.alpha, tag_swap_alpha, needs)
	}
	if result != 0 {
		return result
	}
	r.reach(12)
	return r.start_messages()
}

fn (r &Radio) give_memory(function int, address u64, size u32) {
	r.hw.config_write32(r.hw.context, function, config_swap, low(address))
	r.hw.config_write32(r.hw.context, function, config_swap + 4, high(address))
	r.hw.config_write32(r.hw.context, function, config_swap_size, size)
}

// The two of them agree on where the rings are.
fn (mut r Radio) greet(function int, address u64, status u32, context u32, bell u32) i32 {
	r.write32(function, bell, 1)
	result := r.expect(function, status, 1, ~u32(0), false, 100, 2000000)
	if result != 0 {
		return result
	}
	r.write32(function, context, low(address))
	r.write32(function, context + 4, high(address))
	r.barrier()
	r.write32(function, bell, 2)
	return r.expect(function, status, 2, ~u32(0), false, 100, 2000000)
}

// A function's part of the memory Control was given, in memory the function reaches. The
// table is read where the firmware may have written to it since.
fn (mut r Radio) hand_over(function int, tag u32, size u32) i32 {
	table := &u8(r.secondary.cpu)
	r.barrier()
	offset, length := table_entry(table, size, tag)
	if length == 0 {
		r.note(u32(function), tag, 0)
		return err_protocol
	}
	memory := r.allocate(function, length)
	if memory.size == 0 {
		r.note(u32(function), length, 0)
		return err_again
	}
	unsafe { C.memcpy(memory.cpu, voidptr(table + offset), length) }
	r.barrier()
	r.give_memory(function, memory.address, length)
	return 0
}

fn (mut r Radio) start_alpha() i32 {
	r.reach(13)
	mut result := r.expect(bus.alpha, alpha_exec, exec_running, exec_failed, false, 100, 2000000)
	if result != 0 {
		return result
	}
	r.reach(14)
	r.window = r.allocate(bus.alpha, window_size)
	if r.window.size == 0
		|| !r.make_context(bus.alpha, 192, 234, r.window.address + scratch_at, scratch_size) {
		return err_again
	}
	r.write32(bus.alpha, alpha_window, low(r.window.address))
	r.write32(bus.alpha, alpha_window + 4, high(r.window.address))
	r.write32(bus.alpha, alpha_window_size, u32(window_size))
	result = r.greet(bus.alpha, r.alpha.page.address, alpha_ipc_status, alpha_ipc_context, alpha_ipc)
	if result == 0 {
		r.say(c'n1: the firmware of Alpha runs\n', 0, 0, 0)
	}
	return result
}
