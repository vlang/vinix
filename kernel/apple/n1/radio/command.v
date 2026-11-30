// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Commands to Alpha's firmware: 24 bytes of header and the command's own, written to a
// buffer of ring 1. The answer comes on ring 2 or 3 and names the command and its
// number; bit 30 of the name says that an event is to follow. One command is in flight
// at a time, and one the firmware does not answer is the end of the radio, for what it
// was given may be read at any time later.
//
// After n1-centauri_wifi.c of the Linux driver.
module radio

import apple.n1.bus

// What an event or an answer is of.
const event_flag = u32(0x80000000)
const reply_pending = u32(0x40000000)

// Groups of commands are in the upper half: system, scan, connect.
const command_start = u32(0)
const command_address = u32(1)
const command_interface = u32(2)
const command_interface_stop = u32(3)
const command_host_power = u32(6)
const command_power_saving = u32(7)
const command_capabilities = u32(8)
const command_country = u32(9)
const command_channels = u32(19)
const command_lifetime = u32(43)
const command_tx_profile = u32(52)
const command_scan_stop = u32(0x10001)
const command_scan = u32(0x1000f)
const command_connect = u32(0x20000)
const command_disconnect = u32(0x20001)

const event_connected = u32(0x80000000)
const event_associated = u32(0x80000001)
const event_disconnected = u32(0x80000003)
const event_left = u32(0x80000004)
const event_scan_done = u32(0x80000005)
const event_channel = u32(0x80000030)

const command_limit = u32(1500000)
const command_payload = buffer_size - header_size

// Of 802.11: what is made of the firmware's status of a command or an event, see join.v.
const status_idle = u16(326)

// Not of the interface: the firmware answered that it would not. The number is of those
// the interface calls I/O errors.
const err_refused = i32(-8)

// Publishes a command. `payload` may be r.reply, r.message or the like, or nil with 0.
fn (mut r Radio) submit(id u32, payload &u8, size u32) i32 {
	if r.command_busy {
		return err_again
	}
	if size > command_payload {
		return err_invalid
	}
	slot := r.command_head
	next := (slot + 1) % ring_slots[1]
	tail := r.alpha.read(transfer_tails, 1)
	if tail >= ring_slots[1] {
		r.say(c'n1: the command ring is at %u\n', tail, 0, 0)
		r.fault(err_protocol)
		return err_protocol
	}
	if next == tail {
		return err_again
	}
	r.command_sequence++
	offset := command_buffers + u32(slot) * buffer_size
	packet := r.window_at(offset)
	unsafe { C.memset(voidptr(packet), 0, header_size) }
	put16(packet, 0x10, u16(header_size + size))
	put16(packet, 0x12, r.command_sequence)
	put32(packet, 0x14, id)
	if size != 0 {
		unsafe { C.memcpy(voidptr(packet + header_size), voidptr(payload), size) }
	}
	descriptor := r.window_at(transfers_at + u32(slot) * 16)
	put32(descriptor, 0, 1 | (header_size + size) << 8)
	put64(descriptor, 4, r.window.address + offset)
	put32(descriptor, 12, u32(slot) + 1)
	r.barrier()
	r.command_head = next
	r.command_id = id
	r.command_busy = true
	r.reply_size = 0
	r.reply_status = 0
	r.reply_more = false
	r.command_deadline = r.now() + command_limit
	r.alpha.write(transfer_heads, 1, next)
	r.barrier()
	r.write32(bus.alpha, bell_rings, 1)
	return 0
}

// An answer is in r.packet.
fn (mut r Radio) answer(id u32, sequence u16, status u16, more bool, size u32) {
	if !r.command_busy || sequence != r.command_sequence || id != r.command_id {
		return
	}
	r.command_busy = false
	r.reply_status = status
	r.reply_more = more
	r.reply_size = size
	unsafe { C.memcpy(voidptr(&r.reply[0]), voidptr(&r.packet[header_size]), size) }
	if status != 0 {
		r.last_command = id
		r.last_status = status
		r.say(c'n1: command 0x%x: firmware status %u\n', id, status, 0)
	}
}

// False if the command in flight is not answered in time, which is the end.
fn (mut r Radio) in_time() bool {
	if !r.command_busy || r.now() < r.command_deadline {
		return true
	}
	r.unanswered()
	return false
}

fn (mut r Radio) unanswered() {
	r.last_command = r.command_id
	r.last_status = 0
	r.say(c'n1: command 0x%x was not answered\n', r.command_id, 0, 0)
	r.fault(err_timeout)
}

// Waits for the answer to the command in flight.
fn (mut r Radio) answered() i32 {
	mut turns := command_limit / 500 + 100
	for {
		if !r.service() {
			return r.failure
		}
		if !r.command_busy {
			return if r.reply_status != 0 { err_refused } else { i32(0) }
		}
		if !r.in_time() {
			return r.failure
		}
		// The clock may stand still.
		if turns == 0 {
			r.unanswered()
			return r.failure
		}
		turns--
		r.pause(500)
	}
	return err_timeout
}

// Gives a command and waits for its answer. Its payload is in r.message.
fn (mut r Radio) command(id u32, size u32) i32 {
	result := r.submit(id, unsafe { &r.message[0] }, size)
	return if result != 0 { result } else { r.answered() }
}

// One byte of payload, and no matter whether the firmware will.
fn (mut r Radio) command_byte(id u32, value u8) i32 {
	r.message[0] = value
	result := r.command(id, 1)
	return if result == err_refused { i32(0) } else { result }
}

fn (r &Radio) public(result i32) i32 {
	return if result == err_refused { err_io } else { result }
}

// The interface has an address and is started.
fn (mut r Radio) configure() i32 {
	unsafe { C.memcpy(voidptr(&r.message[0]), voidptr(&r.mac[0]), 6) }
	result := r.command(command_address, 6)
	if result != 0 {
		return result
	}
	r.clear_message()
	r.message[1] = 0x0b
	return r.command(command_interface, 5)
}
