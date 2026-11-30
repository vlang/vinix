// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Control: the boot ROM, the loader and the firmware of function 0.
module chip

// An image as Apple makes them: a table, the pieces, and the ticket at the end.
fn make_image(mut c Chip) []u8 {
	// The second table: what the firmware wants to find where.
	swaps := ['msww', 'mswb', 'mswc', 'tbtm', 'cras']
	sizes := [u32(0x9000), 0x7000, 0xb000, 0x5000, 0x1000]
	mut second := []u8{len: 0x30 + 16 * swaps.len}
	for i, b in 'rkosftab'.bytes() {
		second[0x20 + i] = b
	}
	set(mut second, 0x28, 4, u64(swaps.len))
	mut at := u32(0x400)
	for i, name in swaps {
		for j, b in name.bytes() {
			second[0x30 + 16 * i + j] = b
		}
		set(mut second, 0x34 + 16 * i, 4, at)
		set(mut second, 0x38 + 16 * i, 4, sizes[i])
		at += sizes[i] + 0x80
		c.needs = at - 0x80
	}
	names := ['rkos', 'aciw', '2ftb', 'ccaf']
	mut pieces := [][]u8{}
	pieces << []u8{len: 0x2345, init: u8(index * 7 + 1)}
	pieces << []u8{len: 0x3210, init: u8(index * 11 + 3)}
	pieces << second
	pieces << []u8{len: 0x20, init: u8(index)}
	mut image := []u8{len: 0x30 + 16 * names.len}
	for i, b in 'rkosftab'.bytes() {
		image[0x20 + i] = b
	}
	set(mut image, 0x28, 4, u64(names.len))
	for i, name in names {
		for image.len % 16 != 0 {
			image << 0
		}
		for j, b in name.bytes() {
			image[0x30 + 16 * i + j] = b
		}
		set(mut image, 0x34 + 16 * i, 4, u64(image.len))
		set(mut image, 0x38 + 16 * i, 4, u64(pieces[i].len))
		image << pieces[i]
	}
	ticket := []u8{len: 0x987, init: u8(index * 3 + 5)}
	set(mut image, 0x10, 4, u64(image.len))
	set(mut image, 0x14, 4, u64(ticket.len))
	image << ticket
	return image
}

// Another image than the model's own. One without a ticket is given one.
pub fn (mut c Chip) take_image(image []u8) {
	c.image = image.clone()
	if le(c.image, 0x10, 4) == 0 {
		set(mut c.image, 0x10, 4, u64(c.image.len))
		set(mut c.image, 0x14, 4, 0x987)
		c.image << []u8{len: 0x987, init: u8(index * 3 + 5)}
	}
	at, length := c.second()
	c.needs = u32(length)
	for i in 0 .. (length - 0x30) / 16 {
		end := u32(le(c.image, at + 0x34 + 16 * i, 4) + le(c.image, at + 0x38 + 16 * i, 4))
		if end > c.needs {
			c.needs = end
		}
	}
}

// Where the second table is in the image.
pub fn (c &Chip) second() (int, int) {
	for i in 0 .. int(le(c.image, 0x28, 4)) {
		if c.image[0x30 + 16 * i..0x34 + 16 * i].bytestr() == '2ftb' {
			return int(le(c.image, 0x34 + 16 * i, 4)), int(le(c.image, 0x38 + 16 * i, 4))
		}
	}
	return 0, 0
}

fn swap_tag(function int) string {
	return ['mswc', 'msww', 'mswb'][function]
}

fn (c &Chip) swap(function int) (u64, u64) {
	at, length := c.second()
	table := c.image[at..at + length]
	for i in 0 .. int(le(table, 0x28, 4)) {
		if table[0x30 + 16 * i..0x34 + 16 * i].bytestr() == swap_tag(function) {
			return le(table, 0x34 + 16 * i, 4), le(table, 0x38 + 16 * i, 4)
		}
	}
	return 0, 0
}

// What the firmware leaves in a function's part of the memory.
fn (c &Chip) swap_bytes(function int) []u8 {
	_, size := c.swap(function)
	return []u8{len: int(size), init: u8(index * 13 + function + (index >> 8))}
}

fn (mut c Chip) config_address(function int) u64 {
	return u64(c.config[function][0xf88]) | u64(c.config[function][0xf8c]) << 32
}

// A function was told of memory: Control of all of it, or a function of its own part.
fn (mut c Chip) memory_given(function int) {
	address := c.config_address(function)
	size := c.config[function][0xf90]
	if c.stage_control == 1 {
		if function != 0 || size != c.needs {
			c.fail('function ${function} has ${size} bytes before the firmware starts')
		}
		at, length := c.second()
		if c.bytes(0, address, size)[..length] != c.image[at..at + length] {
			c.fail('the memory of the firmware does not begin with its table')
		}
		return
	}
	if c.stage_control != 2 || !c.control_greeted {
		c.fail('function ${function} has memory at stage ${c.stage_control}')
		return
	}
	_, wanted := c.swap(function)
	if size != wanted || c.bytes(function, address, size) != c.swap_bytes(function) {
		c.fail('function ${function} is handed the wrong memory, ${size} bytes')
	}
	c.handed[function] = true
}

fn (mut c Chip) control_read(offset u32) u32 {
	if offset == 0x8000 && c.skip_loader && c.stage_control == 4 {
		c.stage_control = 1
		return 4
	}
	return match offset {
		0x8000 {
			if c.booted { c.stage_control } else { c.first_stage }
		}
		0x8040 { c.response }
		0x8050 { c.ipc_control }
		else {
			c.fail('Control is read at ${offset:x}')
			~u32(0)
		}
	}
}

fn (mut c Chip) control_write(offset u32, value u32) {
	c.registers[offset] = value
	match offset {
		0x803c, 0x8044, 0x8048, 0x804c, 0x807c, 0x8074, 0x8054, 0x8058 {}
		0x9000 {
			if !c.booted {
				c.rom(value)
			} else {
				c.control_bell(value)
			}
		}
		0x9070 {
			c.loader(value)
		}
		0x907c {
			if value == 1 && c.stage_control == 2 {
				c.later(c.delay, .control_greets, 0, [], 1)
			} else if value == 2 && c.ipc_control == 1 {
				c.later(c.delay, .control_ready, 0, [], 2)
			} else {
				c.fail('Control is told ${value} at ${c.ipc_control}')
			}
		}
		0x900c, 0x9010, 0x9014 {
			c.control_ring(int(offset - 0x9000) / 4, value)
		}
		else {
			c.fail('Control is written ${value:x} at ${offset:x}')
		}
	}
}

fn (mut c Chip) address_of(lower u32) u64 {
	return u64(c.registers[lower]) | u64(c.registers[lower + 4]) << 32
}

// The boot ROM is told to go.
fn (mut c Chip) rom(value u32) {
	if value != 1 || 0x803c !in c.registers || c.registers[0x803c] != 0 || c.registers[0x804c] != 0x20 {
		c.fail('the boot ROM is told the wrong things')
	}
	if c.registers[0x807c] != c.platform {
		c.fail('the platform is ${c.registers[0x807c]:x}')
	}
	c.booted = true
	c.descriptor = c.address_of(0x8044)
	d := c.bytes(0, c.descriptor, 0x20)
	size := le(d, 8, 4)
	if d[12..] != []u8{len: 20} || size != u64((c.image.len + 0xfff) & ~0xfff) {
		c.fail('the image is described as ${d.hex()}')
	}
	image := c.bytes(0, le(d, 0, 8), size)
	if image[..c.image.len] != c.image || image[c.image.len..].any(it != 0) {
		c.fail('the image is not what the boot ROM is given')
	}
	if c.barriers == 0 {
		c.fail('the image may not be visible yet')
	}
	c.later(700000, .image_answer, 0, [], 0)
}

fn (mut c Chip) loader(value u32) {
	if value != 1 || c.stage_control != 1 || c.registers[0x8074] != 0x62746632
		|| c.registers[0x804c] != 0x20 || c.address_of(0x8044) != c.descriptor {
		c.fail('the loader is told the wrong things')
	}
	if c.config_address(0) == 0 {
		c.fail('the loader has no memory for the firmware')
		return
	}
	c.later(900000, .control_runs, 0, [], 0)
}

fn (mut c Chip) control_index(array int, which int) u64 {
	header := c.bytes(0, c.context_control, 0x68)
	count := if array % 2 == 0 { int(le(header, 0x30, 2)) } else { int(le(header, 0x32, 2)) }
	if which >= count {
		c.fail('index ${which} of array ${array} of Control')
		return 0
	}
	return le(header, 0x10 + 8 * array, 8) + u64(2 * which)
}

// What a context must have in it whatever the function, and the indices that must not
// lie over each other.
fn (mut c Chip) check_context(function int, address u64, transfers int, completions int) {
	h := c.bytes(function, address, 0x8000)
	if le(h, 0, 2) != 768 || le(h, 2, 2) != 0x68 || le(h, 4, 4) != 0 || le(h, 8, 8) != address + 0x68
		|| le(h, 0x30, 2) != u64(completions) || le(h, 0x32, 2) != u64(transfers) || le(h, 0x44, 2) != 16
		|| le(h, 0x46, 2) != 16 || h[0x48..0x58].any(it != 0) || h[0x68..].any(it != 0) {
		c.fail('the context of function ${function} is ${h[..0x70].hex()}')
	}
	mut at := address + 0x78
	for i in 0 .. 4 {
		if le(h, 0x10 + 8 * i, 8) != at {
			c.fail('indices ${i} of function ${function} are at ${le(h, 0x10 + 8 * i, 8):x}')
		}
		at += u64(2 * if i % 2 == 0 { completions } else { transfers })
	}
	if transfers == 192 {
		at = (at + 15) & ~u64(15)
	}
	if le(h, 0x3c, 8) != at || le(h, 0x34, 8) != (at + 256 + 3) & ~u64(3) {
		c.fail('the message rings of function ${function} are at ${le(h, 0x34, 8):x} and ${le(h, 0x3c, 8):x}')
	}
	scratch := le(h, 0x58, 8)
	size := le(h, 0x60, 8)
	if function == 0 {
		if scratch != (le(h, 0x34, 8) + 256 + 7) & ~u64(7) || size != 0 {
			c.fail('the scratch memory of Control is at ${scratch:x}')
		}
	} else if scratch != c.window + 0x800000 || size != 0x500000 {
		c.fail('the scratch memory of Alpha is at ${scratch:x}, ${size:x}')
	}
}

fn (mut c Chip) control_due(d Due) {
	match d.what {
		.image_answer {
			c.response = c.image_response
			if c.response == 1 {
				c.later(300000, .loader_waits, 0, [], 0)
			}
		}
		.loader_waits {
			c.stage_control = c.loader_stage
		}
		.control_runs {
			// The firmware fills the memory it was given, over its own table too.
			base := c.config_address(0)
			for function in 0 .. 3 {
				at, _ := c.swap(function)
				c.store(0, base + at, c.swap_bytes(function))
			}
			if c.spoil_table {
				for i in 0 .. 5 {
					c.store(0, base + 0x38 + u64(16 * i), [u8(0), 0, 0xff, 0x7f])
				}
			}
			c.stage_control = c.control_stage_ok
		}
		.control_greets {
			c.ipc_control = 1
		}
		.control_ready {
			c.context_control = c.address_of(0x8054)
			c.check_context(0, c.context_control, 13, 1)
			c.control_greeted = true
			c.ipc_control = 2
		}
		.control_messages {
			c.take_control_messages(u16(d.value))
		}
		.hello {
			c.answer_hello()
		}
		else {}
	}
}

fn (mut c Chip) control_bell(value u32) {
	if c.ipc_control != 2 || value != u32(c.control_head) + 1 || value > 15 {
		c.fail('message ${value} to Control at ${c.ipc_control}')
	}
	c.control_head = u16(value)
	c.later(c.delay, .control_messages, 0, [], value)
}

fn (mut c Chip) take_control_messages(head u16) {
	header := c.bytes(0, c.context_control, 0x68)
	for c.control_taken < head {
		d := c.bytes(0, le(header, 0x3c, 8) + u64(16 * c.control_taken), 16)
		length := le(d, 0, 4) >> 8
		if d[0] != 1 || length == 0 || length > 512 || le(d, 12, 4) != u64(c.control_taken) + 1 {
			c.fail('a message to Control is described as ${d.hex()}')
		}
		c.control_message(c.bytes(0, le(d, 4, 8), length))
		c.control_taken++
	}
	mut tail := []u8{len: 2}
	set(mut tail, 0, 2, c.control_taken)
	c.store(0, c.control_index(1, 0), tail)
}

fn (mut c Chip) control_message(m []u8) {
	c.messages_seen++
	if c.messages_seen == 1 {
		if m != [u8(9), 0, 0xff, 0xff] {
			c.fail('the first message to Control is ${m.hex()}')
		}
		return
	}
	// Transfer rings 4, 3 and 5, their buffers in line: 1024, 1024 and 256 bytes.
	id := [4, 3, 5][c.messages_seen - 2] or {
		c.fail('a message too many to Control: ${m.hex()}')
		return
	}
	mut wanted := [u8(1), 0, [u8(0), 0, 0, 0x10, 0x10, 0x04][id], 0x40]
	wanted << [u8(id), 0, 0, 0]
	wanted << m[8..16]
	wanted << []u8{len: 8, init: 0xff}
	wanted << [u8(16), 0, 0xff, 0xff, u8(id), 0, 0x40, 0]
	wanted << []u8{len: 0x34 - 0x20}
	if m != wanted {
		c.fail('ring ${id} of Control is opened with ${m.hex()}')
	}
	footer := if id == 5 { u32(256) } else { u32(1024) }
	c.dma(0, le(m, 8, 8), u64(16 * (footer + 16)))
	c.rings_control[id] = ControlRing{ open: true, address: le(m, 8, 8), footer: footer }
}

// A doorbell of the rings 3 to 5.
fn (mut c Chip) control_ring(id int, value u32) {
	if !c.rings_control[id].open || value > 15 {
		c.fail('the bell of ring ${id} of Control is rung, ${value}')
		return
	}
	if id == 3 {
		if c.rings_control[4].head != 15 || c.rings_control[5].head != 15 || value != 1 {
			c.fail('Control is greeted before it can answer')
		}
		e := c.bytes(0, c.rings_control[3].address, 16 + 64)
		mut wanted := [u8(1), 64, 0, 0]
		wanted << []u8{len: 8}
		wanted << [u8(1), 0, 0, 0, 64, 0]
		wanted << []u8{len: 62}
		if e != wanted {
			c.fail('the greeting is ${e.hex()}')
		}
		c.hello_seen = true
		c.later(c.delay, .hello, 0, [], 0)
		return
	}
	c.rings_control[id].head = u16(value)
	footer := c.rings_control[id].footer
	for i in 0 .. int(value) {
		e := c.bytes(0, c.rings_control[id].address + u64(i) * (footer + 16), 16)
		if le(e, 0, 4) != 1 | u64(footer) << 8 || le(e, 4, 8) != 0 || le(e, 12, 4) != u64(i) + 1 {
			c.fail('buffer ${i} of ring ${id} of Control is described as ${e.hex()}')
		}
	}
}

fn (mut c Chip) answer_hello() {
	mut e := []u8{len: 24}
	set(mut e, 0, 4, u64(c.hello_length) << 8 | 1)
	e[15] = 4
	set(mut e, 16, 2, 64)
	set(mut e, 18, 2, c.hello_code)
	c.store(0, c.rings_control[4].address, e)
	c.store(0, c.control_index(1, 4), [u8(1), 0])
	if c.handed[0] && c.handed[1] && c.handed[2] {
		c.later(400000, .alpha_runs, 0, [], 0)
	} else {
		c.fail('Control is greeted before the functions have their memory')
	}
}
