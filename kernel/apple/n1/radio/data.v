// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Ethernet frames. Four rings of 2048: the buffers given to the device to receive into
// (12) and what completes of them (15), the frames to send (25) and what completes of
// those (76). The frames received stay in their buffers until they are read; those that
// come while there is no network are given back unread.
//
// After n1-centauri_wifi.c of the Linux driver.
module radio

import apple.n1.bus

const cr_sent = u32(192) // the vector of ring 76
const cr_received = u32(207) // of ring 15
const tr_receive = u32(12)
const tr_send = u32(25)

// Received frames taken before the device is told that their buffers are there again.
const received_batch = u32(32)
// Receive buffers whose completions made no sense, before the ring is given up.
const received_lost_max = u32(64)
// Frames sent are described by the kind of their class and how long they may wait, in
// microseconds. Class 4 is what makes the firmware prepare the packet itself.
const send_metadata = (u64(6) << 27) | (u64(4) << 15)
const send_lifetime = u64(2000000)

// A completion ring (the first two) or transfer ring of the data path. Ring 24, 14 and
// so on are of no use to a station.
fn (mut r Radio) open_data_ring(id u16) i32 {
	transfer := id == 12 || id == 25
	vector := if id == 76 {
		u32(192)
	} else if id == 15 {
		u32(207)
	} else {
		u32(id)
	}
	offset := if id == 76 {
		completions_sent
	} else if id == 15 {
		completions_received
	} else if id == 12 {
		transfers_receive
	} else {
		transfers_send
	}
	receive := id == 12 || id == 15
	bell := if receive { u16(11) } else { u16(18) }
	// The interrupt the ring would be told of by. It is named as the Linux driver does,
	// though none is ever sent.
	interrupt := if receive { u16(8) } else { u16(3) }
	unsafe { C.memset(voidptr(r.window_at(offset)), 0, u32(data_slots) * 32) }
	if transfer {
		r.alpha.write(transfer_tails, vector, 0)
		r.alpha.write(transfer_heads, vector, 0)
	} else {
		r.alpha.write(completion_heads, vector, 0)
		r.alpha.write(completion_tails, vector, 0)
	}
	m := unsafe { &r.message[0] }
	r.clear_message()
	r.message[0] = if transfer { u8(1) } else { u8(2) }
	r.message[2] = if id == 12 { u8(0) } else { u8(4) }
	put16(m, 4, id)
	put16(m, 6, u16(vector))
	put64(m, 8, r.window.address + offset)
	if transfer {
		put64(m, 0x10, ~u64(0))
		put16(m, 0x18, data_slots)
		put16(m, 0x1a, if id == 12 { u16(12) } else { u16(76) })
		put16(m, 0x1c, bell)
		put16(m, 0x1e, if id == 12 { u16(0x220) } else { u16(0) })
		put32(m, 0x20, 16)
		put16(m, 0x24, interrupt)
	} else {
		put16(m, 0x10, data_slots)
		put16(m, 0x12, if id == 15 { u16(12) } else { u16(0xffff) })
		put16(m, 0x14, bell)
		put32(m, 0x18, 1)
		put16(m, 0x1c, interrupt)
	}
	return r.alpha_message((if transfer { u32(0x34) } else { u32(0x2c) }) + 10)
}

fn (mut r Radio) open_data() i32 {
	for i in u32(0) .. 4 {
		result := r.open_data_ring(data_rings[i])
		if result != 0 {
			r.note(data_rings[i], u32(-result), 0)
			return result
		}
		r.data_open |= u32(1) << i
		if data_rings[i] == 12 {
			r.post_buffers()
		}
	}
	return 0
}

// In this order: completions before what completes on them.
const data_rings = [u16(76), 15, 12, 25]!
const sent_open = u32(1)
const received_open = u32(6)
const send_open = u32(8)

fn (mut r Radio) post_buffers() {
	for slot in u16(0) .. data_slots - 1 {
		unsafe { C.memset(voidptr(r.window_at(receive_buffers + u32(slot) * receive_buffer)), 0, receive_buffer) }
		r.describe_buffer(slot, slot + 1)
	}
	r.received_post = data_slots - 1
	r.barrier()
	r.alpha.write(transfer_heads, tr_receive, r.received_post)
	r.barrier()
	r.write32(bus.alpha, bell_received, 1)
}

// Buffer `cookie` (from 1) is the device's again, by the descriptor of `slot`.
fn (mut r Radio) describe_buffer(slot u16, cookie u16) {
	descriptor := r.window_at(transfers_receive + u32(slot) * 16)
	put32(descriptor, 0, 1 | receive_buffer << 8)
	put64(descriptor, 4, r.window.address + receive_buffers + u32(cookie - 1) * receive_buffer)
	put32(descriptor, 12, cookie)
}

// Whether the device has put something behind the last received frame.
fn (mut r Radio) frames_wait() bool {
	if r.data_open & received_open != received_open {
		return false
	}
	if r.data_head == r.received_tail {
		head := r.alpha.read(completion_heads, cr_received)
		if head >= data_slots {
			r.say(c'n1: receive completions are at %u\n', head, 0, 0)
			r.fault(err_protocol)
			return false
		}
		r.data_head = head
		r.barrier()
	}
	return r.data_head != r.received_tail
}

// Looks at the next received frame, if there is one: where it is, its size (0: none that
// could be handed on) and the buffer it is in (0: none that could be given back).
fn (mut r Radio) look() bool {
	if r.frame_known {
		return true
	}
	if !r.frames_wait() {
		return false
	}
	// Not over a descriptor the device has not read yet.
	if (r.received_post + 1) % data_slots == r.alpha.read(transfer_tails, tr_receive) {
		return false
	}
	completion := r.window_at(completions_received + u32(r.received_tail) * 32)
	unsafe { C.memcpy(voidptr(&r.entry[0]), voidptr(completion), 32) }
	e := unsafe { &r.entry[0] }
	cookie := get16(e, 4)
	length := u32(get16(e, 6))
	footer := get32(e, 12)
	r.frame_known = true
	r.frame_size = 0
	r.frame_at = 0
	r.frame_cookie = 0
	if get32(e, 0) >> 16 != tr_receive || cookie == 0 || cookie >= data_slots {
		r.rx_bad++
		r.received_lost++
		if r.received_lost > received_lost_max {
			r.say(c'n1: %u receive completions made no sense\n', r.rx_bad, 0, 0)
			r.fault(err_protocol)
			return false
		}
		return true
	}
	r.frame_cookie = cookie
	if get32(e, 8) != 0 || length > receive_buffer {
		r.rx_bad++
		return true
	}
	// Bit 7: it is whole. Bits 12 to 15: so much was put before it. Bit 24: where it
	// begins is in the buffer.
	padding := footer >> 12 & 15
	if footer & 0x80 == 0 || length < padding + frame_min {
		return true
	}
	at := receive_buffers + u32(cookie - 1) * receive_buffer
	offset := if footer & 0x1000000 != 0 { u32(peek16(r.window_at(at), 2)) } else { padding }
	size := length - padding
	if offset > receive_buffer || size > receive_buffer - offset || size > frame_max {
		return true
	}
	r.frame_at = at + offset
	r.frame_size = size
	return true
}

// The frame looked at is done with.
fn (mut r Radio) take() {
	r.frame_known = false
	r.received_tail = (r.received_tail + 1) % data_slots
	if r.frame_cookie != 0 {
		r.describe_buffer(r.received_post, r.frame_cookie)
		r.received_post = (r.received_post + 1) % data_slots
	}
	r.received_due++
	if r.received_due >= received_batch {
		r.publish_received()
	}
}

fn (mut r Radio) publish_received() {
	if r.received_due == 0 {
		return
	}
	r.received_due = 0
	r.barrier()
	r.alpha.write(completion_tails, cr_received, r.received_tail)
	r.alpha.write(transfer_heads, tr_receive, r.received_post)
	r.barrier()
	r.write32(bus.alpha, bell_received, 1)
}

fn (mut r Radio) discard_received() {
	for _ in 0 .. data_slots {
		if !r.look() {
			break
		}
		r.drops++
		r.take()
	}
	if r.phase != state_fault {
		r.publish_received()
	}
}

// The next received Ethernet frame. 0 if there is none, err_again if it is larger than
// `capacity`, err_no_link if none will come any more.
pub fn (mut r Radio) read(out &u8, capacity u32) i32 {
	if out == unsafe { nil } {
		return err_invalid
	}
	if r.phase == state_fault {
		return err_no_link
	}
	if r.phase != state_link {
		return 0
	}
	for _ in 0 .. data_slots {
		if !r.look() {
			break
		}
		size := r.frame_size
		if size == 0 {
			r.drops++
			r.take()
			continue
		}
		if size > capacity {
			return err_again
		}
		unsafe { C.memcpy(voidptr(out), voidptr(r.window_at(r.frame_at)), size) }
		r.take()
		r.rx_frames++
		return i32(size)
	}
	if r.phase == state_fault {
		return err_no_link
	}
	r.publish_received()
	return 0
}

// Queues an Ethernet frame. err_again if the ring is full.
pub fn (mut r Radio) send(frame &u8, length u32) i32 {
	if frame == unsafe { nil } || length < frame_min || length > frame_max {
		return err_invalid
	}
	if r.phase != state_link || r.data_open & send_open == 0 {
		return err_no_link
	}
	if !same(unsafe { frame + 6 }, unsafe { &r.mac[0] }, 6) {
		return err_invalid
	}
	if !r.room() {
		r.reap_sent()
		if r.phase == state_fault {
			return err_no_link
		}
		if !r.room() {
			return err_again
		}
	}
	slot := r.sent_post
	buffer := send_buffers + u32(slot) * buffer_size
	unsafe { C.memcpy(voidptr(r.window_at(buffer)), voidptr(frame), length) }
	descriptor := r.window_at(transfers_send + u32(slot) * 32)
	unsafe { C.memset(voidptr(descriptor), 0, 32) }
	put32(descriptor, 0, 3 | length << 8)
	put64(descriptor, 4, r.window.address + buffer)
	put16(descriptor, 12, slot + 1)
	put64(descriptor, 16, send_metadata)
	put64(descriptor, 24, send_lifetime)
	r.busy[slot] = true
	r.sent_post = (slot + 1) % data_slots
	r.barrier()
	r.alpha.write(transfer_heads, tr_send, r.sent_post)
	r.barrier()
	r.write32(bus.alpha, bell_sent, 1)
	return 0
}

// The buffer of the next frame is not the device's, nor would its descriptor be taken
// for the whole ring being empty.
fn (r &Radio) room() bool {
	return !r.busy[r.sent_post] && (r.sent_post + 1) % data_slots != r.alpha.read(transfer_tails, tr_send)
}

// What became of the frames sent. A completion names the last of several frames, or the
// only one: the count is there if one of its flags says so.
fn (mut r Radio) reap_sent() {
	if r.data_open & sent_open == 0 {
		return
	}
	head := r.alpha.read(completion_heads, cr_sent)
	if head >= data_slots {
		r.say(c'n1: transmit completions are at %u\n', head, 0, 0)
		r.fault(err_protocol)
		return
	}
	if head == r.sent_tail {
		return
	}
	r.barrier()
	e := unsafe { &r.entry[0] }
	for _ in 0 .. data_slots {
		if r.sent_tail == head {
			break
		}
		completion := r.window_at(completions_sent + u32(r.sent_tail) * 32)
		unsafe { C.memcpy(voidptr(e), voidptr(completion), 32) }
		if get32(e, 0) >> 16 == tr_send && !r.complete(get16(e, 4), get16(e, 9), r.entry[1], r.entry[12]) {
			r.say(c'n1: a transmit completion of frame %u, count %u, flags 0x%x\n', get16(e, 4),
				get16(e, 9), r.entry[1])
			r.fault(err_protocol)
			return
		}
		r.sent_tail = (r.sent_tail + 1) % data_slots
	}
	r.barrier()
	r.alpha.write(completion_tails, cr_sent, r.sent_tail)
	r.barrier()
	r.write32(bus.alpha, bell_sent, 1)
}

fn (mut r Radio) complete(cookie u16, wire u16, flags u8, status u8) bool {
	counted := flags & 1 != 0 || flags & 0xe == 8
	if cookie == 0 || cookie > data_slots || counted != (wire != 0) || wire >= data_slots {
		return false
	}
	count := if counted { wire } else { u16(1) }
	first := (cookie + data_slots - count) % data_slots
	for i in u16(0) .. count {
		if !r.busy[(first + i) % data_slots] {
			return false
		}
	}
	for i in u16(0) .. count {
		r.busy[(first + i) % data_slots] = false
		if status == 0 || status == 0x83 {
			r.tx_frames++
		} else {
			r.tx_failed++
		}
	}
	return true
}
