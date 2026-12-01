// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The FIFO between the MTP and us, a DockChannel, and the frames in it: Linux's
// soc/apple/dockchannel.c (GPL-2.0-only OR MIT) for the registers, dockchannel-hid.c
// (GPL-2.0 OR MIT) for the frames. It is looked at and never waited for, with its
// interrupts off.
//
// A frame that is not whole yet stays in the buffer. One whose header or checksum is
// wrong costs one byte of what was received, not all of it as in Linux, and the next one
// is looked for from there: whatever came between two good frames, the second is found.
// The firmware crashes over a frame of ours with another inside it, so a frame is written
// in one go, once there is room for all of it.
module mtpcore

import apple.spi_keyboard.spicore

const fifo_irq_mask = u64(0x0)
const fifo_irq_flag = u64(0x4)

const fifo_send32 = u64(0x10)
const fifo_send_free = u64(0x14)
const fifo_receive8 = u64(0x1c)
const fifo_receive32 = u64(0x28)
const fifo_receive_count = u64(0x2c)

// A header of 8 bytes, a body of up to 64 KiB, and the checksum.
const header_bytes = u32(8)
const frame_extra = u32(12)
pub const frame_bytes = u32(0xfffc + 12)
// Nothing longer is taken for a frame while none is known to begin.
const lost_bytes = u32(0x1000)
// What a FIFO can say it holds, at most: anything above is none that answers.
const fifo_nonsense = u32(0x10000)

// How long a frame may take to arrive: from one piece to the next, and all of it.
const piece_us = 1000000
const frame_us = 2000000
// How long the FIFO may make no sense, and how much of it may be no frame.
const nonsense_us = 1000000
const garbage_bytes = u32(0x40000)
// What one call looks at, in bytes that are summed up or stepped over.
const parse_bytes = u32(0x20000)

const send_frame_bytes = 128
const send_frame_us = 1000000

struct Fifo {
mut:
	// What is in the buffer.
	head u32
	tail u32
	// No frame is known to begin at the head.
	lost bool
	// When the last byte came, and when the frame at the head was first seen incomplete.
	piece_at u64
	frame_at u64
	waiting  bool
	// Since when its count is nonsense.
	nonsense_at u64
	nonsense    bool
	// Bytes stepped over since the last good frame.
	garbage u32
	// The frame that is to be sent, and since when.
	frame        [128]u8
	frame_length u32
	frame_owner  u32
	frame_since  u64
	// For the report.
	received u64
	dropped  u64
	good     u64
}

// The count of a register, as far as it can be one. A FIFO that answers with anything
// else for a second is given up.
fn (mut c Core) fifo_count(register u64, now u64) u32 {
	mut value := c.read32(c.board.fifo + register)
	if register == fifo_send_free {
		value &= c.board.free_mask
	}
	if value < fifo_nonsense {
		if register == fifo_receive_count {
			c.fifo.nonsense = false
		}
		return if value > c.board.fifo_size { c.board.fifo_size } else { value }
	}
	if !c.fifo.nonsense {
		c.fifo.nonsense = true
		c.fifo.nonsense_at = now
	} else if now - c.fifo.nonsense_at >= nonsense_us {
		c.fail('the FIFO answers with nonsense', c.board.fifo + register, u64(value))
	}
	return 0
}

// Empty the FIFO into the buffer, as far as there is room.
fn (mut c Core) receive(now u64) {
	mut count := c.fifo_count(fifo_receive_count, now)
	if count == 0 || c.dead {
		return
	}
	mut f := unsafe { &c.fifo }
	if f.head != 0 && c.board.buffer_size - f.tail < count {
		unsafe { C.memmove(c.board.buffer, c.board.buffer + f.head, f.tail - f.head) }
		f.tail -= f.head
		f.head = 0
	}
	if count > c.board.buffer_size - f.tail {
		count = c.board.buffer_size - f.tail
	}
	if count == 0 {
		return
	}
	f.received += u64(count)
	f.piece_at = now
	for count >= 4 {
		value := c.read32(c.board.fifo + fifo_receive32)
		unsafe {
			p := c.board.buffer + f.tail
			p[0] = u8(value)
			p[1] = u8(value >> 8)
			p[2] = u8(value >> 16)
			p[3] = u8(value >> 24)
		}
		f.tail += 4
		count -= 4
	}
	for count > 0 {
		// The low byte of this one is how many bytes the rest of it holds.
		value := c.read32(c.board.fifo + fifo_receive8)
		unsafe {
			c.board.buffer[f.tail] = u8(value >> 8)
		}
		f.tail++
		count--
	}
}

fn sum_words(p &u8, bytes u32) u32 {
	mut sum := u32(0)
	for at := u32(0); at < bytes; at += 4 {
		sum += le32(unsafe { p + at })
	}
	return sum
}

// What is at the head of the buffer can be the beginning of a frame.
fn (c &Core) plausible(p &u8, held u32) bool {
	if unsafe { p[0] } != header_bytes {
		return false
	}
	if held < header_bytes {
		return true
	}
	length := le16(unsafe { p + 2 })
	if length & 3 != 0 {
		return false
	}
	if !c.fifo.lost {
		return true
	}
	channel := unsafe { p[1] }
	return (channel == channel_command || channel == channel_report)
		&& unsafe { p[5] } < interfaces && length <= lost_bytes
}

// Step over a byte that begins no frame.
fn (mut c Core) step_over() {
	mut f := unsafe { &c.fifo }
	if !f.lost {
		f.lost = true
		// What the M1's does when it has missed something: the key that repeats may be one
		// whose release is among it.
		spicore.cancel_repeat(&c.decoder)
	}
	f.head++
	f.waiting = false
	f.dropped++
	f.garbage++
	if f.garbage >= garbage_bytes {
		c.fail('the FIFO holds no frames', c.board.fifo + fifo_receive_count, u64(f.garbage))
	}
}

// The frame at the head has taken too long. Asked only when all there is has been read.
fn (mut c Core) overdue(now u64) bool {
	mut f := unsafe { &c.fifo }
	if !f.waiting {
		f.waiting = true
		f.frame_at = now
	}
	return now - f.piece_at >= piece_us || now - f.frame_at >= frame_us
}

// The frames that are complete, one after the other.
fn (mut c Core) parse(out &u8, capacity u32, mode i32, now u64) u32 {
	mut f := unsafe { &c.fifo }
	mut used := u32(0)
	mut work := u32(0)
	for work < parse_bytes && f.head < f.tail && !c.dead {
		held := f.tail - f.head
		p := unsafe { c.board.buffer + f.head }
		work++
		if !c.plausible(p, held) {
			c.step_over()
			continue
		}
		length := if held < header_bytes { u32(0) } else { le16(unsafe { p + 2 }) }
		if held < length + frame_extra {
			if !c.overdue(now) {
				break
			}
			c.step_over()
			continue
		}
		work += length + frame_extra
		if sum_words(p, length + frame_extra) != 0xffffffff {
			c.step_over()
			continue
		}
		if used != 0 && capacity - used < report_room && c.is_report(p) {
			break
		}
		f.lost = false
		f.waiting = false
		f.garbage = 0
		f.good++
		f.head += length + frame_extra
		used += c.dispatch(p, length, unsafe { out + used }, capacity - used, mode, now)
	}
	if f.head == f.tail {
		f.head = 0
		f.tail = 0
	}
	return used
}

// Put a frame together around a command of `size` bytes, which the caller has written
// where it goes. None is on its way, and it fits.
fn (mut c Core) compose(index u32, flags u8, size u32, now u64) {
	mut f := unsafe { &c.fifo }
	padded := (size + 3) & ~u32(3)
	length := padded + header_bytes
	mut p := unsafe { &f.frame[0] }
	unsafe {
		p[0] = u8(header_bytes)
		p[1] = channel_command
		p[2] = u8(length)
		p[3] = u8(length >> 8)
		p[4] = c.faces[index].sequence
		p[5] = u8(index)
		p[6] = 0
		p[7] = 0
		p[8] = flags
		p[9] = 0
		p[10] = u8(size)
		p[11] = u8(size >> 8)
		p[12] = 0
		p[13] = 0
		p[14] = 0
		p[15] = 0
		for at := size; at < padded; at++ {
			p[16 + at] = 0
		}
		sum := ~sum_words(p, length + header_bytes)
		end := length + header_bytes
		p[end] = u8(sum)
		p[end + 1] = u8(sum >> 8)
		p[end + 2] = u8(sum >> 16)
		p[end + 3] = u8(sum >> 24)
	}
	f.frame_length = length + frame_extra
	f.frame_owner = index
	f.frame_since = now
}

// Write the frame that waits, if all of it fits.
fn (mut c Core) send_frame(now u64) {
	mut f := unsafe { &c.fifo }
	if f.frame_length == 0 {
		return
	}
	if c.fifo_count(fifo_send_free, now) >= f.frame_length {
		for at := u32(0); at < f.frame_length; at += 4 {
			c.write32(c.board.fifo + fifo_send32, le32(unsafe { &f.frame[at] }))
		}
		f.frame_length = 0
		c.faces[f.frame_owner].sent = true
		c.faces[f.frame_owner].sent_at = now
	} else if now - f.frame_since >= send_frame_us {
		f.frame_length = 0
		c.finish(f.frame_owner, .unsent, 0, now)
	}
}
