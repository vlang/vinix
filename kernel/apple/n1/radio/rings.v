// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// ACIPC, the interface to the functions' firmware. A function is given a context: four
// arrays of indices, and the descriptors of its first ring, which carries the messages
// that open the others. A transfer ring (TR) is what the host gives the device, a
// completion ring (CR) what the device has to say of it; the host writes the heads of
// the one and the tails of the other, the device the opposite.
//
// Alpha's rings 1 to 4 carry commands, two kinds of answers and events, and received
// beacons. Their buffers, descriptors and completions are all in the window, 32 MiB of
// memory given to it in one piece, of which the firmware has 5 MiB for itself.
//
// After n1-centauri_ipc.c and n1-centauri_wifi.c of the Linux driver.
module radio

import apple.n1.bus

// The window.
const window_size = u64(0x2000000)
const completions_at = u32(0x100000) // of rings 1 to 4
const completions_sent = u32(0x200000)
const completions_received = u32(0x240000)
const transfers_at = u32(0x400000) // of rings 1 to 4
const transfers_receive = u32(0x520000)
const transfers_send = u32(0x540000)
const ring_span = u32(0x20000)
const command_buffers = u32(0x600000)
const buffer_size = u32(2048)
const scratch_at = u32(0x800000)
const scratch_size = u32(0x500000)
const receive_buffers = u32(0x1000000)
const receive_buffer = u32(4096)
const send_buffers = u32(0x1800000)
const data_slots = u16(2048)

const buffers_at = [u32(0), command_buffers, 0x620000, 0x680000, 0x700000]!
const ring_slots = [u16(0), 64, 192, 96, 192]!

// Alpha's doorbells.
const bell_rings = u32(0x1004) // rings 0 to 4
const bell_sent = u32(0x1030)
const bell_received = u32(0x1050)

const header_size = u32(24) // of a command, an answer and an event

// The four arrays of indices of a context.
const completion_heads = 0 // the device's
const transfer_tails = 1 // the device's
const completion_tails = 2
const transfer_heads = 3

struct Context {
mut:
	page     bus.Memory
	messages bus.Memory
	index    [4]u32
	count    [4]u32 // how many indices there are of each
	mtr      u32 // descriptors of the message ring
	head     u16
}

fn (mut r Radio) make_context(function int, transfers u16, completions u16, scratch u64, scratch_bytes u64) bool {
	mut c := unsafe { if function == bus.alpha { &r.alpha } else { &r.control } }
	c.page = r.allocate(function, 0x8000)
	c.messages = r.allocate(function, 0x4000)
	if c.page.size == 0 || c.messages.size == 0 {
		return false
	}
	c.index[0] = 0x78
	c.index[1] = c.index[0] + u32(completions) * 2
	c.index[2] = c.index[1] + u32(transfers) * 2
	c.index[3] = c.index[2] + u32(completions) * 2
	c.count[0] = completions
	c.count[1] = transfers
	c.count[2] = completions
	c.count[3] = transfers
	c.mtr = u32(align(c.index[3] + u32(transfers) * 2, if transfers == 192 { u64(16) } else { u64(2) }))
	mcr := u32(align(c.mtr + 256, 4))
	header := &u8(c.page.cpu)
	address := c.page.address
	put16(header, 0, 768)
	put16(header, 2, 0x68)
	put64(header, 8, address + 0x68)
	for i in u32(0) .. 4 {
		put64(header, 0x10 + 8 * i, address + c.index[i])
	}
	put16(header, 0x30, completions)
	put16(header, 0x32, transfers)
	put64(header, 0x34, address + mcr)
	put64(header, 0x3c, address + c.mtr)
	put16(header, 0x44, 16)
	put16(header, 0x46, 16)
	put64(header, 0x58, if scratch != 0 { scratch } else { address + align(mcr + 256, 8) })
	put64(header, 0x60, scratch_bytes)
	r.barrier()
	return true
}

@[inline]
fn (c &Context) read(array int, which u32) u16 {
	if which >= c.count[array] {
		return 0
	}
	return peek16(&u8(c.page.cpu), c.index[array] + 2 * which)
}

@[inline]
fn (c &Context) write(array int, which u32, value u16) {
	if which < c.count[array] {
		poke16(&u8(c.page.cpu), c.index[array] + 2 * which, value)
	}
}

// Puts r.message into the first ring of a context, as its message `head`.
fn (mut r Radio) put_message(c &Context, size u32) {
	slot := u32(c.head)
	descriptor := unsafe { &u8(c.page.cpu) + c.mtr + 16 * slot }
	unsafe { C.memcpy(voidptr(&u8(c.messages.cpu) + 512 * (slot + 1)), voidptr(&r.message[0]), size) }
	put32(descriptor, 0, 1 | size << 8)
	put64(descriptor, 4, c.messages.address + 512 * (slot + 1))
	put32(descriptor, 12, slot + 1)
}

fn (mut r Radio) clear_message() {
	unsafe { C.memset(voidptr(&r.message[0]), 0, 512) }
}

// A message to Control. There are fifteen of them at most, for its ring is never wrapped.
fn (mut r Radio) control_message(size u32) i32 {
	if r.control.head >= 15 || size == 0 || size > 512 {
		return err_again
	}
	r.put_message(unsafe { &r.control }, size)
	r.barrier()
	r.control.head++
	r.write32(bus.control, control_bell, r.control.head)
	return r.consumed(unsafe { &r.control }, r.control.head, 1200000)
}

// Waits for the device to have taken `head` messages.
fn (mut r Radio) consumed(c &Context, head u16, limit u32) i32 {
	end := r.now() + limit
	mut turns := limit / 100 + 100
	for {
		if c.read(transfer_tails, 0) == head {
			r.barrier()
			return 0
		}
		if r.now() >= end || turns == 0 {
			r.note(u32(head), c.read(transfer_tails, 0), 0)
			return err_timeout
		}
		turns--
		r.pause(100)
	}
	return err_timeout
}

// Control's other rings: what the host and Control say to each other (CCHI), of which
// only the greeting is needed, and its log, which is given buffers and not read.
fn (mut r Radio) start_messages() i32 {
	r.hello_rx = r.allocate(bus.control, 0x8000)
	r.hello_tx = r.allocate(bus.control, 0x8000)
	r.debug_rx = r.allocate(bus.control, 0x4000)
	if r.hello_rx.size == 0 || r.hello_tx.size == 0 || r.debug_rx.size == 0 {
		return err_again
	}
	r.clear_message()
	r.message[0] = 9
	r.message[2] = 0xff
	r.message[3] = 0xff
	mut result := r.control_message(4)
	if result == 0 {
		result = r.open_control(4, r.hello_rx.address, 1024)
	}
	if result == 0 {
		result = r.open_control(3, r.hello_tx.address, 1024)
	}
	if result == 0 {
		result = r.open_control(5, r.debug_rx.address, 256)
	}
	if result != 0 {
		return result
	}
	received := &u8(r.hello_rx.cpu)
	logged := &u8(r.debug_rx.cpu)
	for i in u32(0) .. 15 {
		put32(received, i * 1040, 1 | u32(1024) << 8)
		put32(received, i * 1040 + 12, i + 1)
		put32(logged, i * 272, 1 | u32(256) << 8)
		put32(logged, i * 272 + 12, i + 1)
	}
	r.barrier()
	r.write32(bus.control, control_bell + 4 * 4, 15)
	r.write32(bus.control, control_bell + 4 * 5, 15)
	greeting := &u8(r.hello_tx.cpu)
	put32(greeting, 0, 1 | u32(64) << 8)
	put32(greeting, 12, 1)
	put16(greeting, 16, 64)
	r.barrier()
	r.write32(bus.control, control_bell + 4 * 3, 1)
	end := r.now() + 2000000
	mut turns := u32(20100)
	for r.control.read(transfer_tails, 4) == 0 {
		if r.now() >= end || turns == 0 {
			r.note(4, 0, 0)
			return err_timeout
		}
		turns--
		r.pause(100)
	}
	r.barrier()
	length := peek32(received, 0) >> 8
	code := u32(peek8(received, 18)) | u32(peek8(received, 19)) << 8
	if length < 8 || code != 0 {
		r.note(length, code, 0)
		return err_protocol
	}
	return 0
}

// A transfer ring of Control with its buffers in line, `footer` bytes each.
fn (mut r Radio) open_control(id u16, address u64, footer u32) i32 {
	words := footer >> 2
	mut shift := u32(0)
	for shift < 4 && words >> shift & 1 == 0 {
		shift++
	}
	r.clear_message()
	r.message[0] = 1
	r.message[2] = u8(words >> shift)
	r.message[3] = u8(shift << 4)
	m := unsafe { &r.message[0] }
	put16(m, 4, id)
	put64(m, 8, address)
	put64(m, 0x10, ~u64(0))
	put16(m, 0x18, 16)
	put16(m, 0x1a, 0xffff)
	put16(m, 0x1c, id)
	put16(m, 0x1e, 0x40)
	return r.control_message(0x34)
}

fn (r &Radio) window_at(offset u32) &u8 {
	return unsafe { &u8(r.window.cpu) + offset }
}

// A message to Alpha, which says through the indices that it took it. The rings it can
// speak on already are looked at meanwhile.
fn (mut r Radio) alpha_message(size u32) i32 {
	head := r.alpha.head
	if head >= 15 || size > 512 {
		return err_again
	}
	r.put_message(unsafe { &r.alpha }, size)
	r.barrier()
	r.alpha.head++
	r.alpha.write(transfer_heads, 0, head + 1)
	if head != 0 {
		r.alpha.write(transfer_heads, 8, head + 1)
	}
	r.barrier()
	r.write32(bus.alpha, bell_rings, 1)
	end := r.now() + 2000000
	mut turns := u32(20100)
	for {
		if !r.service() {
			return r.failure
		}
		taken := r.alpha.read(transfer_tails, 0)
		if taken >= head + 1 {
			r.barrier()
			r.acknowledge()
			return 0
		}
		if r.now() >= end || turns == 0 {
			r.note(u32(head) + 1, taken, 0)
			return err_timeout
		}
		turns--
		r.pause(100)
	}
	return err_timeout
}

// What completes on the rings 0 to 4 says nothing the descriptors do not: it is taken as
// it comes.
fn (mut r Radio) acknowledge() {
	for i in u32(0) .. 5 {
		r.alpha.write(completion_tails, i, r.alpha.read(completion_heads, i))
	}
	r.barrier()
}

// The completion and the transfer ring of a ring of commands or events.
fn (mut r Radio) open_pair(id u16) i32 {
	m := unsafe { &r.message[0] }
	r.clear_message()
	r.message[0] = 2
	put16(m, 4, id)
	put16(m, 6, id)
	put64(m, 8, r.window.address + completions_at + u32(id - 1) * ring_span)
	put16(m, 0x10, 1024)
	put16(m, 0x12, 0xffff)
	result := r.alpha_message(0x2c)
	if result != 0 {
		return result
	}
	r.clear_message()
	r.message[0] = 1
	put16(m, 4, id)
	put16(m, 6, id)
	put64(m, 8, r.window.address + transfers_at + u32(id - 1) * ring_span)
	put64(m, 0x10, ~u64(0))
	put16(m, 0x18, ring_slots[id])
	put16(m, 0x1a, id)
	put16(m, 0x1c, id)
	put16(m, 0x1e, 0x40)
	put16(m, 0x24, 2)
	return r.alpha_message(0x34)
}

// Gives the device a buffer to write an event or an answer to.
fn (mut r Radio) post_receive(ring int, slot u16) {
	descriptor := r.window_at(transfers_at + u32(ring - 1) * ring_span + u32(slot) * 16)
	offset := buffers_at[ring] + u32(slot) * buffer_size
	unsafe { C.memset(voidptr(r.window_at(offset)), 0, buffer_size) }
	put32(descriptor, 0, 1 | buffer_size << 8)
	put64(descriptor, 4, r.window.address + offset)
	put32(descriptor, 12, u32(slot) + 1)
}

// The rings, the interface, and what the firmware says of itself.
fn (mut r Radio) start_radio() i32 {
	r.reach(15)
	for id in u16(1) .. 5 {
		result := r.open_pair(id)
		if result != 0 {
			return result
		}
	}
	for ring in 2 .. 5 {
		for slot in u16(0) .. ring_slots[ring] - 1 {
			r.post_receive(ring, slot)
		}
		r.rx_next[ring] = 0
		r.rx_head[ring] = ring_slots[ring] - 1
		r.barrier()
		r.alpha.write(transfer_heads, u32(ring), ring_slots[ring] - 1)
	}
	r.rings_up = true
	r.barrier()
	r.write32(bus.alpha, bell_rings, 1)
	mut result := r.rest(400000)
	r.reach(16)
	if result == 0 {
		result = r.command(command_start, 0)
	}
	if result == 0 {
		result = r.configure()
	}
	if result == 0 {
		result = r.rest(1000000)
	}
	if result != 0 {
		return result
	}
	r.reach(17)
	result = r.read_reports()
	if result != 0 {
		return result
	}
	r.reach(18)
	result = r.open_data()
	if result != 0 {
		return result
	}
	// As cfg80211 has the Linux driver do when the interface comes up. The firmware may
	// decline.
	result = r.command_byte(command_power_saving, 0)
	if result == 0 {
		r.say(c'n1: the radio is up\n', 0, 0, 0)
	}
	return result
}

// Looks at the rings for a while.
fn (mut r Radio) rest(us u32) i32 {
	end := r.now() + us
	mut turns := us / 1000 + 100
	for {
		if !r.service() {
			return r.failure
		}
		if r.now() >= end || turns == 0 {
			return 0
		}
		turns--
		r.pause(1000)
	}
	return 0
}

// Looks at everything the device may have written. False if the radio is no more.
fn (mut r Radio) service() bool {
	if r.phase == state_fault {
		return false
	}
	r.alpha_stage = r.read32(bus.alpha, alpha_exec)
	if r.alpha_stage != exec_running {
		r.say(c'n1: the firmware of Alpha is at stage 0x%x\n', r.alpha_stage, 0, 0)
		r.fault(err_io)
		return false
	}
	if !r.rings_up {
		return true
	}
	r.drain()
	if r.phase != state_fault && r.secret_held {
		r.release_secret()
	}
	if r.phase != state_fault {
		r.reap_sent()
	}
	if r.phase != state_fault && r.phase != state_link {
		r.discard_received()
	}
	return r.phase != state_fault
}

fn (mut r Radio) drain() {
	mut posted := false
	for ring in 2 .. 5 {
		for _ in 0 .. ring_slots[ring] {
			slot := r.rx_next[ring]
			descriptor := r.window_at(transfers_at + u32(ring - 1) * ring_span + u32(slot) * 16)
			if peek8(descriptor, 15) & 4 == 0 {
				break
			}
			r.barrier()
			packet := r.window_at(buffers_at[ring] + u32(slot) * buffer_size)
			size := u32(peek16(packet, 0x10))
			r.rx_next[ring] = (slot + 1) % ring_slots[ring]
			if size >= header_size && size <= buffer_size {
				unsafe { C.memcpy(voidptr(&r.packet[0]), voidptr(packet), size) }
				r.received(ring, size)
			} else {
				r.rx_bad++
			}
			// The slot before the one just taken is the one that is free.
			r.post_receive(ring, r.rx_head[ring])
			r.rx_head[ring] = (r.rx_head[ring] + 1) % ring_slots[ring]
			r.barrier()
			r.alpha.write(transfer_heads, u32(ring), r.rx_head[ring])
			posted = true
		}
	}
	r.acknowledge()
	if posted {
		r.write32(bus.alpha, bell_rings, 1)
	}
}

// An event or an answer is in r.packet.
fn (mut r Radio) received(ring int, size u32) {
	p := unsafe { &r.packet[0] }
	if ring == 4 {
		r.beacon(unsafe { p + header_size }, size - header_size)
		return
	}
	status := get16(p, 0xe)
	sequence := get16(p, 0x12)
	wire := get32(p, 0x14)
	id := wire & ~reply_pending
	if id & event_flag == 0 {
		r.answer(id, sequence, status, wire & reply_pending != 0, size - header_size)
		return
	}
	match id {
		event_scan_done {
			r.scan_done = true
			r.scan_status = status
		}
		event_connected {
			if r.joining {
				r.connect_event = true
				r.connect_status = status
			}
		}
		event_disconnected, event_left {
			r.lost_event = true
			r.lost_status = status
			if id == event_left {
				r.leave_pending = false
			}
		}
		event_channel, event_associated {}
		else {
			if r.unknown < unknown_events {
				r.unknown++
				r.say(c'n1: event 0x%x, status %u, %u bytes\n', id, status, size - header_size)
			}
		}
	}
}
