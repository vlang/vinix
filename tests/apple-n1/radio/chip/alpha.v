// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Alpha's rings: the messages that open them, the command ring, the rings of answers and
// events, and the data rings. What the firmware makes of a command is in firmware.v.
module chip

fn (mut c Chip) alpha_read(offset u32) u32 {
	return match offset {
		0x8 { c.stage_alpha }
		0xc { c.ipc_alpha }
		else {
			c.fail('Alpha is read at ${offset:x}')
			~u32(0)
		}
	}
}

fn (mut c Chip) alpha_write(offset u32, value u32) {
	c.registers1[offset] = value
	c.doorbells[offset]++
	match offset {
		0x10, 0x14, 0x18, 0x1c, 0x20 {}
		0x1028 {
			if c.stage_alpha != 2 {
				c.fail('Alpha is greeted at stage ${c.stage_alpha}')
			}
			if value == 1 && c.ipc_alpha == 0 {
				c.window = u64(c.registers1[0x18]) | u64(c.registers1[0x1c]) << 32
				if c.registers1[0x20] != 0x2000000 {
					c.fail('the window is ${c.registers1[0x20]:x} bytes')
				}
				// What the firmware has for itself, and what nobody has.
				for part in unused {
					C.memset(c.dma(1, c.window + part[0], part[1] - part[0]), 0xa5, uint(part[1] - part[0]))
				}
				c.later(c.delay, .alpha_greets, 0, [], 1)
			} else if value == 2 && c.ipc_alpha == 1 {
				c.context_alpha = u64(c.registers1[0x10]) | u64(c.registers1[0x14]) << 32
				c.check_context(1, c.context_alpha, 192, 234)
				c.later(c.delay, .alpha_ready, 0, [], 2)
			} else {
				c.fail('Alpha is told ${value} at ${c.ipc_alpha}')
			}
		}
		0x1004 {
			c.bell_is_after_index([0, 1, 2, 3, 4])
			if c.ipc_alpha != 2 || value != 1 {
				c.fail('the bell of the first rings is rung with ${value}')
			}
			if c.index(3, 0) != c.alpha_taken {
				c.later(c.delay, .alpha_messages, 0, [], 0)
			}
			if c.ring(1).open && c.index(3, 1) != c.ring(1).cursor {
				c.later(c.delay, .commands, 0, [], 0)
			}
		}
		0x1030 {
			c.bell_is_after_index([25])
			if !c.ring(25).open {
				c.fail('the transmit bell of a ring that is not open')
			}
			c.later(c.delay, .sent, 0, [], 0)
		}
		0x1050 {
			c.bell_is_after_index([12])
			if !c.ring(12).open {
				c.fail('the receive bell of a ring that is not open')
			}
		}
		else {
			c.fail('Alpha is written ${value:x} at ${offset:x}')
		}
	}
}

// Of the window: where the driver has nothing to write.
const unused = [[u64(0), 0x200000]!, [u64(0x210000), 0x240000]!, [u64(0x250000), 0x400000]!,
	[u64(0x400400), 0x420000]!, [u64(0x420c00), 0x440000]!, [u64(0x440600), 0x460000]!,
	[u64(0x460c00), 0x520000]!, [u64(0x530000), 0x540000]!, [u64(0x550000), 0x600000]!,
	[u64(0x6b0000), 0x700000]!, [u64(0x760000), 0x1000000]!, [u64(0x1c00000), 0x2000000]!]

// Complains if the driver wrote where it has nothing to write.
pub fn (mut c Chip) check_unused() {
	for part in unused {
		p := c.dma(1, c.window + part[0], part[1] - part[0])
		if unsafe { p[0] != 0xa5 || C.memcmp(p, p + 1, uint(part[1] - part[0] - 1)) != 0 } {
			c.fail('the driver wrote between ${part[0]:x} and ${part[1]:x} of the window')
		}
	}
}

fn (mut c Chip) index_pointer(array int, which int) &u8 {
	if !c.mastered[1] {
		c.fail('Alpha uses memory, which it was not let')
	}
	if c.ipc_alpha != 2 || which >= c.index_counts[array] {
		c.fail('index ${which} of array ${array} of Alpha')
		return unsafe { &c.nowhere[0] }
	}
	return unsafe { &u8(c.index_base[array]) + 2 * which }
}

pub fn (mut c Chip) index(array int, which int) u16 {
	p := c.index_pointer(array, which)
	return unsafe { u16(p[0]) | u16(p[1]) << 8 }
}

pub fn (mut c Chip) set_index(array int, which int, value u16) {
	p := c.index_pointer(array, which)
	unsafe {
		p[0] = u8(value)
		p[1] = u8(value >> 8)
	}
}

fn (mut c Chip) alpha_due(d Due) {
	match d.what {
		.alpha_runs {
			c.stage_alpha = c.alpha_stage_ok
		}
		.alpha_greets {
			c.ipc_alpha = 1
		}
		.alpha_ready {
			header := c.bytes(1, c.context_alpha, 0x68)
			for i in 0 .. 4 {
				c.index_counts[i] = int(le(header, if i % 2 == 0 { 0x30 } else { 0x32 }, 2))
				c.index_base[i] = c.dma(1, le(header, 0x10 + 8 * i, 8), u64(2 * c.index_counts[i]))
			}
			c.ipc_alpha = 2
		}
		.alpha_messages {
			c.take_alpha_messages()
		}
		.commands {
			c.take_commands()
		}
		.packet {
			if d.bytes.len >= 24 && le(d.bytes, 20, 4) == 0x80000005 {
				c.scanning = false
			}
			c.put_packet(d.ring, d.bytes)
		}
		.sent {
			c.take_sent()
		}
		.reread {
			if c.reading == int(d.value) && c.bytes(1, c.window + 0x600000 + 2048 * u64(d.ring) + 24,
				u64(d.bytes.len)) != d.bytes {
				c.fail('the command of a join is gone before the join is over')
			}
		}
		.lost {
			c.stage_alpha = d.value
		}
		else {}
	}
}

// The firmware crashes after a while.
pub fn (mut c Chip) crash(after u64) {
	c.later(after, .lost, 0, [], 3)
}

pub fn (c &Chip) ring(id int) &Ring {
	return c.rings[id] or { &Ring{} }
}

fn (mut c Chip) take_alpha_messages() {
	head := c.index(3, 0)
	if head > 15 || (head > 1 && c.index(3, 8) != head) {
		c.fail('messages to Alpha are at ${head}, ${c.index(3, 8)}')
		return
	}
	header := c.bytes(1, c.context_alpha, 0x68)
	for c.alpha_taken < head {
		d := c.bytes(1, le(header, 0x3c, 8) + u64(16 * c.alpha_taken), 16)
		length := le(d, 0, 4) >> 8
		if d[0] != 1 || length == 0 || length > 512 || le(d, 12, 4) != u64(c.alpha_taken) + 1 {
			c.fail('a message to Alpha is described as ${d.hex()}')
			return
		}
		c.alpha_message(c.bytes(1, le(d, 4, 8), length))
		c.alpha_taken++
		c.set_index(0, 0, c.index(0, 0) + 1)
	}
	c.set_index(1, 0, c.alpha_taken)
}

// What opens each ring, the address of it left out.
const openings = {
	1001: '0200000001000100' + '----------------' + '0004ffff' + '000000000000000000000000000000000000000000000000'
	1002: '0200000002000200' + '----------------' + '0004ffff' + '000000000000000000000000000000000000000000000000'
	1003: '0200000003000300' + '----------------' + '0004ffff' + '000000000000000000000000000000000000000000000000'
	1004: '0200000004000400' + '----------------' + '0004ffff' + '000000000000000000000000000000000000000000000000'
	1:    '0100000001000100' + '----------------' + 'ffffffffffffffff' + '4000010001004000' + '0000000002000000' + '000000000000000000000000'
	2:    '0100000002000200' + '----------------' + 'ffffffffffffffff' + 'c000020002004000' + '0000000002000000' + '000000000000000000000000'
	3:    '0100000003000300' + '----------------' + 'ffffffffffffffff' + '6000030003004000' + '0000000002000000' + '000000000000000000000000'
	4:    '0100000004000400' + '----------------' + 'ffffffffffffffff' + 'c000040004004000' + '0000000002000000' + '000000000000000000000000'
	1076: '020004004c00c000' + '----------------' + '0008ffff' + '1200000001000000' + '0300' + '000000000000000000000000000000000000000000000000'
	1015: '020004000f00cf00' + '----------------' + '00080c00' + '0b00000001000000' + '0800' + '000000000000000000000000000000000000000000000000'
	12:   '010000000c000c00' + '----------------' + 'ffffffffffffffff' + '00080c000b002002' + '1000000008000000' + '00000000000000000000000000000000000000000000'
	25:   '0100040019001900' + '----------------' + 'ffffffffffffffff' + '00084c0012000000' + '1000000003000000' + '00000000000000000000000000000000000000000000'
}
const places = {
	1001: u64(0x100000)
	1002: 0x120000
	1003: 0x140000
	1004: 0x160000
	1:    0x400000
	2:    0x420000
	3:    0x440000
	4:    0x460000
	1076: 0x200000
	1015: 0x240000
	12:   0x520000
	25:   0x540000
}
const watched = [1, 2, 3, 4, 12, 25]!
const order = [1001, 1, 1002, 2, 1003, 3, 1004, 4, 1076, 1015, 12, 25]

fn (mut c Chip) alpha_message(m []u8) {
	if m.len < 16 {
		c.fail('a message to Alpha of ${m.len} bytes')
		return
	}
	kind := int(m[0])
	id := int(le(m, 4, 2)) + if kind == 2 { 1000 } else { 0 }
	if c.opened.len >= order.len || order[c.opened.len] != id {
		c.fail('ring ${id} is opened out of turn')
	}
	if id !in openings {
		return
	}
	wanted := openings[id]
	got := m.hex()
	if got[..16] != wanted[..16] || got[32..] != wanted[32..] || got.len != wanted.len
		|| le(m, 8, 8) != c.window + places[id] {
		c.fail('ring ${id} is opened with ${got}')
	}
	c.opened << u16(id)
	if kind == 1 {
		stride := if id == 25 { u64(32) } else { u64(16) }
		size := u16(le(m, 0x18, 2))
		if c.index(3, id) != 0 || c.index(1, id) != 0 {
			c.fail('ring ${id} is opened with its indices at ${c.index(3, id)} and ${c.index(1, id)}')
		}
		c.rings[id] = &Ring{
			open:   true
			base:   le(m, 8, 8)
			size:   size
			stride: stride
			copy:   c.bytes(1,
				le(m, 8, 8), stride * size)
		}
	} else {
		c.heads[id - 1000] = 0
	}
}

// What the driver has written is visible from now on. Entries whose index was written
// must have been written, and made visible, before it was.
fn (mut c Chip) made_visible() {
	if c.ipc_alpha != 2 {
		return
	}
	for id in watched {
		if id !in c.rings {
			continue
		}
		mut ring := unsafe { c.rings[id] }
		head := c.index(3, id)
		if head >= ring.size {
			c.fail('the head of ring ${id} is ${head}')
			continue
		}
		now := c.dma(1, ring.base, ring.stride * ring.size)
		mut slot := ring.seen
		for slot != head {
			at := int(ring.stride) * int(slot)
			if unsafe { C.memcmp(now + at, &ring.copy[at], uint(ring.stride)) } != 0 {
				c.fail('descriptor ${slot} of ring ${id} may be seen late')
			}
			if slot == ring.slot && ring.ahead.len > 0
				&& unsafe { C.memcmp(c.ahead(id, slot), ring.ahead.data, 2048) } != 0 {
				c.fail('what descriptor ${slot} of ring ${id} points at may be seen late')
			}
			slot = (slot + 1) % ring.size
		}
		ring.seen = head
		// The device marks the descriptors it has used, which is not of the driver.
		unsafe { C.memcpy(ring.copy.data, now, uint(ring.copy.len)) }
		if id == 1 || id == 25 {
			ring.slot = head
			if ring.ahead.len == 0 {
				ring.ahead = []u8{len: 2048}
			}
			unsafe { C.memcpy(ring.ahead.data, c.ahead(id, head), 2048) }
		}
	}
}

// What a descriptor that has not been given yet will point at: the buffers of these two
// rings are in line.
fn (mut c Chip) ahead(id int, slot u16) &u8 {
	base := if id == 1 { u64(0x600000) } else { u64(0x1800000) }
	return c.dma(1, c.window + base + u64(slot) * 2048, 2048)
}

fn (mut c Chip) bell_is_after_index(ids []int) {
	if !c.strict || c.ipc_alpha != 2 {
		return
	}
	for id in ids {
		if id in c.rings && c.index(3, id) != (unsafe { c.rings[id] }).seen {
			c.fail('the head of ring ${id} may be seen after its bell')
		}
	}
}

fn (mut c Chip) take_commands() {
	mut ring := c.ring(1)
	head := c.index(3, 1)
	if head >= ring.size {
		c.fail('the head of the command ring is ${head}')
		return
	}
	for ring.cursor != head {
		slot := ring.cursor
		d := c.bytes(1, ring.base + 16 * u64(slot), 16)
		size := le(d, 0, 4) >> 8
		if d[0] != 1 || le(d, 12, 4) != u64(slot) + 1 || size < 24 || size > 2048
			|| le(d, 4, 8) != c.window + 0x600000 + 2048 * u64(slot) {
			c.fail('a command is described as ${d.hex()}')
			return
		}
		p := c.bytes(1, le(d, 4, 8), size)
		ring.cursor = (slot + 1) % ring.size
		c.set_index(1, 1, ring.cursor)
		c.set_index(0, 1, c.index(0, 1) + 1)
		c.sequence++
		if p[..16].any(it != 0) || le(p, 16, 2) != size || le(p, 18, 2) != c.sequence {
			c.fail('a command begins with ${p[..24].hex()}')
		}
		c.command(u32(le(p, 20, 4)), p[24..])
	}
}

// Queues an event or an answer: what is after the first 24 bytes of it.
pub fn (mut c Chip) packet(after u64, ring int, id u32, status u16, sequence u16, payload []u8) {
	mut p := []u8{len: 24}
	set(mut p, 0xe, 2, status)
	set(mut p, 0x10, 2, u64(24 + payload.len))
	set(mut p, 0x12, 2, sequence)
	set(mut p, 0x14, 4, id)
	p << payload
	c.later(after, .packet, ring, p, 0)
}

pub fn (mut c Chip) event(after u64, id u32, status u16) {
	c.packet(after, 3, id, status, 0, []u8{len: 8})
}

// Any bytes at all, as the device could write them.
pub fn (mut c Chip) raw(after u64, ring int, bytes []u8) {
	c.later(after, .packet, ring, bytes, 0)
}

fn (mut c Chip) put_packet(id int, bytes []u8) {
	mut ring := c.ring(id)
	if !ring.open || ring.cursor == c.index(3, id) {
		c.overruns++
		return
	}
	slot := ring.cursor
	at := ring.base + 16 * u64(slot)
	d := c.bytes(1, at, 16)
	buffer := le(d, 4, 8)
	places_of := [u64(0), 0, 0x620000, 0x680000, 0x700000]
	if le(d, 0, 4) != 1 | 2048 << 8 || le(d, 12, 4) != u64(slot) + 1
		|| buffer != c.window + places_of[id] + 2048 * u64(slot) {
		c.fail('buffer ${slot} of ring ${id} is described as ${d.hex()}')
		return
	}
	if c.bytes(1, buffer, 2048).any(it != 0) {
		c.fail('buffer ${slot} of ring ${id} is not empty')
	}
	c.store(1, buffer, bytes[..if bytes.len < 2048 { bytes.len } else { 2048 }])
	c.store(1, at + 15, [u8(4)])
	ring.cursor = (slot + 1) % ring.size
	c.set_index(1, id, ring.cursor)
	c.set_index(0, id, c.index(0, id) + 1)
}

// The device has a frame for the host. `extended`: where it begins is in the buffer.
pub fn (mut c Chip) deliver(frame []u8, padding int, extended bool) bool {
	mut prefix := padding
	mut footer := u32(0x80) | u32(padding) << 12
	if extended {
		prefix = 40
		footer |= 1 << 24
	}
	mut bytes := []u8{len: prefix, init: 0xee}
	if extended {
		set(mut bytes, 2, 2, u64(prefix))
	}
	bytes << frame
	return c.complete_received(bytes, 12, u32(padding + frame.len), 0, footer, 0)
}

// A receive completion of any kind, for a buffer the driver gave. `cookie` overrides the
// one of the descriptor if it is not zero.
pub fn (mut c Chip) complete_received(bytes []u8, kind u16, length u32, word u32, footer u32, cookie u16) bool {
	mut ring := c.ring(12)
	head := c.heads[15]
	next := (head + 1) % 2048
	if !ring.open || ring.cursor == c.index(3, 12) || next == c.index(2, 207) {
		return false
	}
	d := c.bytes(1, ring.base + 16 * u64(ring.cursor), 16)
	own := le(d, 12, 4)
	if le(d, 0, 4) != 1 | 4096 << 8 || own == 0 || own > 2047
		|| le(d, 4, 8) != c.window + 0x1000000 + (own - 1) * 4096 {
		c.fail('receive buffer ${ring.cursor} is described as ${d.hex()}')
		return false
	}
	c.store(1, le(d, 4, 8), bytes[..if bytes.len < 4096 { bytes.len } else { 4096 }])
	ring.cursor = (ring.cursor + 1) % ring.size
	c.set_index(1, 12, ring.cursor)
	mut e := []u8{len: 32, init: 0x77}
	set(mut e, 0, 4, u64(kind) << 16 | 0x21)
	set(mut e, 4, 2, if cookie != 0 { u64(cookie) } else { own })
	set(mut e, 6, 2, length)
	set(mut e, 8, 4, word)
	set(mut e, 12, 4, footer)
	c.store(1, c.window + 0x240000 + 32 * u64(head), e)
	c.heads[15] = next
	c.set_index(0, 207, next)
	return true
}

// The device is done with two buffers in the other order than it was given them.
pub fn (mut c Chip) deliver_swapped(first []u8, second []u8) bool {
	head := c.heads[15]
	if !c.deliver(first, 0, false) || !c.deliver(second, 0, false) {
		return false
	}
	one := c.bytes(1, c.window + 0x240000 + 32 * u64(head), 32)
	two := c.bytes(1, c.window + 0x240000 + 32 * u64((head + 1) % 2048), 32)
	c.store(1, c.window + 0x240000 + 32 * u64(head), two)
	c.store(1, c.window + 0x240000 + 32 * u64((head + 1) % 2048), one)
	return true
}

// Whether no buffer was given to the device twice.
pub fn (mut c Chip) distinct() bool {
	mut seen := [2048]bool{}
	mut slot := c.ring(12).cursor
	for slot != c.index(3, 12) {
		cookie := int(le(c.bytes(1, c.ring(12).base + 16 * u64(slot) + 12, 4), 0, 4))
		if cookie < 1 || cookie > 2047 || seen[cookie] {
			return false
		}
		seen[cookie] = true
		slot = (slot + 1) % 2048
	}
	return true
}

// How many buffers the device could receive into.
pub fn (mut c Chip) buffers() int {
	return (int(c.index(3, 12)) + 2048 - int(c.ring(12).cursor)) % 2048
}

fn (mut c Chip) take_sent() {
	mut ring := c.ring(25)
	head := c.index(3, 25)
	if head >= 2048 {
		c.fail('the head of the transmit ring is ${head}')
		return
	}
	for ring.cursor != head {
		slot := ring.cursor
		d := c.bytes(1, ring.base + 32 * u64(slot), 32)
		size := le(d, 0, 4) >> 8
		mut wanted := []u8{len: 32}
		set(mut wanted, 0, 4, 3 | size << 8)
		set(mut wanted, 4, 8, c.window + 0x1800000 + 2048 * u64(slot))
		set(mut wanted, 12, 2, u64(slot) + 1)
		set(mut wanted, 16, 8, 0x30020000)
		set(mut wanted, 24, 8, 2000000)
		if d != wanted || size < 14 || size > 1514 {
			c.fail('a frame is described as ${d.hex()}')
			return
		}
		c.air << c.bytes(1, le(d, 4, 8), size)
		c.tx_taken++
		ring.cursor = (slot + 1) % ring.size
	}
	c.set_index(1, 25, ring.cursor)
	if !c.tx_hold {
		c.complete_sent()
	}
}

// Says what became of the frames taken, `group` of them at a time.
pub fn (mut c Chip) complete_sent() {
	for c.tx_taken > 0 {
		count := if c.tx_taken > c.group { c.group } else { c.tx_taken }
		last := (int(c.tx_done) + count + 2047) % 2048
		if !c.complete_frames(u16(last + 1), if count > 1 { u16(count) } else { u16(0) },
			if count > 1 { u8(1) } else { u8(0) }) {
			return
		}
		c.tx_done = u16((int(c.tx_done) + count) % 2048)
		c.tx_taken -= count
	}
}

pub fn (mut c Chip) complete_frames(cookie u16, count u16, flags u8) bool {
	head := c.heads[76]
	next := (head + 1) % 2048
	if next == c.index(2, 192) {
		return false
	}
	mut e := []u8{len: 32}
	set(mut e, 0, 4, u64(25) << 16)
	e[1] = flags
	set(mut e, 4, 2, cookie)
	set(mut e, 9, 2, count)
	e[12] = c.tx_status
	c.store(1, c.window + 0x200000 + 32 * u64(head), e)
	c.heads[76] = next
	c.set_index(0, 192, next)
	return true
}
