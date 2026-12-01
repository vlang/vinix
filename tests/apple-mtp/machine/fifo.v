// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The FIFO, channel 0 of dockchannel-mtp, from soc/apple/dockchannel.c and m1n1's
// hw/dockchannel.py: 2 KiB each way, written by the word, read by the word or the byte,
// of which the value comes above a byte that says how many there are.
module machine

const fifo_length = u32(0x800)
const queue_length = u32(0x40000)

pub struct Fifo {
pub mut:
	// What the MTP has to say: what is in the FIFO, and what waits behind it. A ring.
	queue []u8
	first u32
	count u32
	// Bytes that may be in the FIFO by now; the others are still on their way.
	arrived u32
	// How much comes at once, and how long until the next.
	piece     u32 = 0x800
	piece_us  u64
	piece_due u64
	// What is put into each count register instead of the truth.
	count_lies bool
	count_lie  u32
	free_lies  bool
	free_lie   u32
	// Our side: the frame that is being written, and what is not taken out yet.
	frame        [4096]u8
	length       u32
	filled       u32
	drained      bool = true // at once
	masked       bool
	acknowledged bool
	words        u64
	byte_reads   u64
	word_reads   u64
	closed       bool // nothing is taken out
}

fn (mut f Fifo) init() {
	f.queue = []u8{len: int(queue_length)}
}

// A frame has been begun and is not whole.
pub fn (f &Fifo) partial() bool {
	return f.length != 0
}

fn (f &Fifo) writing(address u64) bool {
	return address == data_at + 0x10
}

fn (mut m Machine) fifo_run() {
	mut f := unsafe { &m.fifo }
	if f.arrived < f.count && m.us() >= f.piece_due {
		f.arrived += f.piece
		if f.arrived > f.count {
			f.arrived = f.count
		}
		f.piece_due = m.us() + f.piece_us
	}
}

// Bytes of the MTP's, whatever they are.
pub fn (mut m Machine) push(data &u8, length u32) {
	mut f := unsafe { &m.fifo }
	if f.count + length > queue_length {
		panic('the queue overflows')
	}
	for i in u32(0) .. length {
		f.queue[int((f.first + f.count + i) % queue_length)] = unsafe { data[i] }
	}
	f.count += length
	if f.piece_us == 0 {
		f.arrived = f.count
	}
}

// Change a byte that has not been read yet.
pub fn (mut m Machine) spoil(at u32, bits u8) {
	index := int((m.fifo.first + at) % queue_length)
	m.fifo.queue[index] = m.fifo.queue[index] ^ bits
}

pub fn (mut m Machine) push_bytes(data []u8) {
	m.push(data.data, u32(data.len))
}

// As much of it as fits into the FIFO can be read.
fn (f &Fifo) available() u32 {
	return if f.arrived < fifo_length { f.arrived } else { fifo_length }
}

fn (mut f Fifo) take() u32 {
	value := f.queue[int(f.first)]
	f.first = (f.first + 1) % queue_length
	f.count--
	f.arrived--
	return u32(value)
}

fn (mut m Machine) fifo_read(offset u64) u32 {
	mut f := unsafe { &m.fifo }
	if !f.acknowledged {
		m.complain('the FIFO is read before its interrupts are off')
	}
	match offset {
		0x14 {
			if f.free_lies {
				return f.free_lie
			}
			// Twelve bits of it are how much room there is (dock-wstat-mask).
			return if f.closed { u32(0x5a5a_1000) } else { 0x5a5a_1000 | fifo_length }
		}
		0x2c {
			return if f.count_lies { f.count_lie } else { f.available() }
		}
		0x28 {
			if f.available() < 4 && !f.count_lies {
				m.complain('a word is read of ${f.available()} bytes')
			}
			f.word_reads++
			mut value := u32(0)
			for i in 0 .. 4 {
				if f.available() != 0 {
					value |= f.take() << (8 * i)
				}
			}
			return value
		}
		0x1c {
			f.byte_reads++
			if f.available() == 0 {
				if !f.count_lies {
					m.complain('a byte is read of none')
				}
				return 0
			}
			return f.take() << 8 | 1
		}
		else {
			m.complain('read of the FIFO at ${offset:x}')
			return 0
		}
	}
}

fn (mut m Machine) fifo_write(offset u64, value u32) {
	mut f := unsafe { &m.fifo }
	if offset != 0x10 || f.closed || !m.mtp.on {
		m.complain('the FIFO is written ${value:x} at ${offset:x}')
		return
	}
	f.words++
	if f.filled + 4 > 4096 {
		m.complain('a frame without end')
		f.filled = 0
		f.length = 0
		return
	}
	f.frame[f.filled] = u8(value)
	f.frame[f.filled + 1] = u8(value >> 8)
	f.frame[f.filled + 2] = u8(value >> 16)
	f.frame[f.filled + 3] = u8(value >> 24)
	f.filled += 4
	if f.length == 0 {
		if f.frame[0] != 8 || f.frame[3] & 0xf0 != 0 || f.frame[2] & 3 != 0 {
			m.complain('a frame begins with ${value:x}')
		}
		f.length = (u32(f.frame[2]) | u32(f.frame[3] & 0xf) << 8) + 12
	}
	if f.filled < f.length {
		return
	}
	mut sum := u32(0)
	for i := u32(0); i < f.length; i += 4 {
		sum += u32(f.frame[i]) | u32(f.frame[i + 1]) << 8 | u32(f.frame[i + 2]) << 16 | u32(f.frame[i +
			3]) << 24
	}
	if sum != 0xffffffff {
		// The firmware crashes over this: "[dock ch tl]: xsum err".
		m.complain('a frame with a wrong checksum')
	}
	length := f.length
	f.length = 0
	f.filled = 0
	m.hid_take(length)
}

// A frame of the MTP's: channel, sequence number, interface, flags, code and data. What
// the header and the padding hold else is nobody's business (and not zero).
pub fn (mut m Machine) frame(channel u8, sequence u8, face u8, flags u8, code u32, data &u8, length u32) {
	m.frame_said(channel, sequence, face, flags, code, data, length, length)
}

// One that says it is of another length.
pub fn (mut m Machine) frame_said(channel u8, sequence u8, face u8, flags u8, code u32, data &u8, length u32, said u32) {
	mut t := unsafe { &m.hid.scratch[0] }
	padded := (length + 3) & ~u32(3)
	body := padded + 8
	unsafe {
		t[0] = 8
		t[1] = channel
		t[2] = u8(body)
		t[3] = u8(body >> 8)
		t[4] = sequence
		t[5] = face
		t[6] = 0x77
		t[7] = 0x66
		t[8] = flags
		t[9] = 0x55
		t[10] = u8(said)
		t[11] = u8(said >> 8)
		t[12] = u8(code)
		t[13] = u8(code >> 8)
		t[14] = u8(code >> 16)
		t[15] = u8(code >> 24)
		for i in u32(0) .. length {
			t[16 + i] = data[i]
		}
		for i in length .. padded {
			t[16 + i] = 0x44
		}
		mut sum := u32(0)
		for i := u32(0); i < body + 8; i += 4 {
			sum += word32(t, u64(i))
		}
		sum = 0xffffffff - sum
		t[body + 8] = u8(sum)
		t[body + 9] = u8(sum >> 8)
		t[body + 10] = u8(sum >> 16)
		t[body + 11] = u8(sum >> 24)
	}
	m.push(t, body + 12)
}
