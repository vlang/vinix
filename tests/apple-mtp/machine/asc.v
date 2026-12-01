// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The MTP's CPU, the mailbox, and the firmware's half of RTKit: soc/apple/rtkit.c and
// rtkit-helper.c read backwards, with the mailbox of m1n1's asc.c.
module machine

pub struct Message {
pub:
	word     u64
	endpoint u32
}

// A buffer the firmware asks for: of so many bytes, and at an address of its own or at
// none.
pub struct Want {
pub:
	endpoint u32
	size     u64
	address  u64
}

pub enum Found {
	// RUN is set, and the firmware waits to be woken.
	asleep
	// RUN is clear: it begins once it is set, and says hello by itself.
	halted
	// RUN is set, and the hello is in the mailbox already.
	greeted
}

pub struct Given {
pub mut:
	endpoint u32
	address  u64
	size     u64
}

pub struct Mtp {
pub mut:
	found   Found
	control u32 = 0x10
	status  u32 = 0x22
	// What it can do.
	oldest u32 = 11
	newest u32 = 12
	// The parts of the endpoint map: the number of 32 endpoints each, and which.
	parts []u64
	wants []Want
	iop   u64 = 0x20
	ap    u64 = 0x20
	depth int = 16
	// What it does not do, or does wrong.
	no_hello    bool
	no_map      bool
	no_power    bool
	no_ap       bool
	deaf        bool // takes nothing out of the mailbox
	crash_at    u64
	latency     u64 = 300
	map_twice   bool
	ahead       []Message // in the mailbox before anybody looks
	power_first bool      // tells its power before the endpoints are started
	// Where it stands.
	running     bool
	greeted     bool
	agreed      u32
	mapped      int
	started     []u32
	asked       int
	answered    int
	woken       bool
	powered     bool
	on          bool
	crashed     bool
	runs        int
	given       [16]Given
	given_count int
	// Echoes that are still owed, the oldest first.
	owed       [64]u64
	owed_on    [64]u32
	owed_first int
	owed_count int
	// Both ways of the mailbox.
	out_word      [64]u64
	out_on        [64]u32
	out_first     int
	out_count     int
	in_word       [64]u64
	in_on         [64]u32
	in_first      int
	in_count      int
	half          bool
	half_word     u64
	first_read    bool
	read_settled  bool = true
	write_settled bool
	sent_by_us    []Message
	logging       bool = true
}

fn (mut p Mtp) init() {
	p.parts = [u64(0x51f), 0x1_0000_0003]
	p.wants = [Want{1, 0x40000, 0}, Want{2, 0x8000, 0}, Want{4, 0x4000, 0}, Want{8, 0x10000, 0}]
	p.started = []u32{cap: 16}
	p.sent_by_us = []Message{cap: 4096}
}

// What the CPU is like before anything is done to it.
pub fn (mut m Machine) found(how Found) {
	m.mtp.found = how
	m.mtp.control = if how == .halted { u32(0) } else { u32(0x10) }
	m.mtp.status = if how == .halted { u32(0x2a) } else { u32(0x22) }
	m.mtp.running = how != .halted
	if how == .greeted {
		m.mtp_greet()
	}
	for message in m.mtp.ahead {
		m.mtp_send(message.word, message.endpoint)
	}
}

// The DART and the filter are as the references leave them before the CPU is started.
fn (mut m Machine) asc_write(offset u64, value u32) {
	if offset != 0x44 || value != 0x10 {
		m.complain('the CPU control block is written ${value:x} at ${offset:x}')
		return
	}
	m.mtp.runs++
	if m.mtp.runs != 1 {
		m.complain('the CPU is started ${m.mtp.runs} times')
	}
	if !m.dart.locked && !m.dart.attached {
		m.complain('the CPU is started before its DART is')
	}
	if !m.dart.filter_locked && m.dart.filter_written != m.list.len / 52 {
		m.complain('the CPU is started before the filter is set')
	}
	m.mtp.control = value
	if !m.mtp.running {
		m.mtp.running = true
		m.later(m.mtp.latency * 4, .boot, 0, 0, 0)
	}
}

fn (mut m Machine) asc_read(offset u64) u32 {
	return match offset {
		0x44 { m.mtp.control }
		0x48 { m.mtp.status }
		else {
			m.complain('read of the CPU control block at ${offset:x}')
			u32(0)
		}
	}
}

fn (mut m Machine) mtp_boot() {
	// A firmware that has just begun says hello without being asked.
	if !m.mtp.greeted {
		m.mtp_greet()
	}
}

// The firmware puts a message into the mailbox.
pub fn (mut m Machine) mtp_send(word u64, endpoint u32) {
	if m.mtp.out_count >= 64 {
		panic('the mailbox overflows')
	}
	at := (m.mtp.out_first + m.mtp.out_count) % 64
	m.mtp.out_word[at] = word
	m.mtp.out_on[at] = endpoint
	m.mtp.out_count++
}

// One that is owed the same in return.
pub fn (mut m Machine) mtp_notify(word u64, endpoint u32) {
	at := (m.mtp.owed_first + m.mtp.owed_count) % 64
	if m.mtp.owed_count >= 64 {
		panic('too many echoes')
	}
	m.mtp.owed[at] = word
	m.mtp.owed_on[at] = endpoint
	m.mtp.owed_count++
	m.mtp_send(word, endpoint)
}

fn (mut m Machine) mailbox_read32(offset u64) u32 {
	m.mtp_settled('is followed by a register')
	if offset == 0x110 {
		// Without what makes the state of a real one: which entry is next, and how many.
		return 1 | if m.mtp.in_count >= m.mtp.depth { u32(0x10000) } else { u32(0) } | if m.mtp.in_count == 0 {
			u32(0x20000)
		} else {
			u32(0)
		}
	}
	if offset == 0x114 {
		if !m.mtp.running {
			// Nothing says what it reads before the CPU runs.
			m.complain('the mailbox is looked into before the CPU runs')
			return 0
		}
		return 1 | if m.mtp.out_count == 0 { u32(0x20000) } else { u32(0) }
	}
	m.complain('read32 of the mailbox at ${offset:x}')
	return 0
}

// What a message says of memory is read only after a barrier.
fn (mut m Machine) mtp_settled(what string) {
	if !m.mtp.read_settled {
		m.mtp.read_settled = true
		m.complain('a message ${what} without a barrier')
	}
}

fn (mut m Machine) mailbox_read64(offset u64) u64 {
	if m.mtp.out_count == 0 {
		m.complain('read of an empty mailbox at ${offset:x}')
		return ~u64(0)
	}
	at := m.mtp.out_first
	if offset == 0x830 {
		m.mtp_settled('is followed by the next')
		m.mtp.first_read = true
		return m.mtp.out_word[at]
	}
	if offset == 0x838 && m.mtp.first_read {
		m.mtp.first_read = false
		m.mtp.read_settled = false
		m.mtp.out_first = (at + 1) % 64
		m.mtp.out_count--
		// The bits above are not the endpoint's.
		return u64(m.mtp.out_on[at]) | 0xabcd0000_00000000
	}
	m.complain('read64 of the mailbox at ${offset:x}')
	return 0
}

fn (mut m Machine) mailbox_write(offset u64, value u64) {
	if offset == 0x800 && !m.mtp.half {
		if m.mtp.in_count >= m.mtp.depth {
			m.complain('a message into a full mailbox')
			return
		}
		if !m.mtp.write_settled {
			m.complain('a message is sent without a barrier')
		}
		m.mtp.half = true
		m.mtp.half_word = value
		return
	}
	if offset == 0x808 && m.mtp.half {
		m.mtp.half = false
		m.mtp.write_settled = false
		if value > 0xff {
			m.complain('a message is sent to endpoint ${value:x}')
			return
		}
		at := (m.mtp.in_first + m.mtp.in_count) % 64
		m.mtp.in_word[at] = m.mtp.half_word
		m.mtp.in_on[at] = u32(value)
		m.mtp.in_count++
		if m.mtp.logging {
			m.mtp.sent_by_us << Message{m.mtp.half_word, u32(value)}
		}
		return
	}
	m.complain('write64 of ${value:x} to the mailbox at ${offset:x}')
}

// The firmware takes what is there for it.
fn (mut m Machine) mtp_run() {
	if m.mtp.crash_at != 0 && m.us() >= m.mtp.crash_at && !m.mtp.crashed {
		m.mtp_crash()
	}
	if !m.mtp.running || m.mtp.deaf || m.mtp.crashed {
		return
	}
	for m.mtp.in_count > 0 {
		word := m.mtp.in_word[m.mtp.in_first]
		endpoint := m.mtp.in_on[m.mtp.in_first]
		m.mtp.in_first = (m.mtp.in_first + 1) % 64
		m.mtp.in_count--
		m.mtp_take(word, endpoint)
	}
}

pub fn (mut m Machine) mtp_crash() {
	m.mtp.crashed = true
	m.mtp_send(u64(1) << 52 | u64(0x40) << 44, 1)
}

fn (mut m Machine) mtp_take(word u64, endpoint u32) {
	if m.mtp.owed_count != 0 && m.mtp.owed[m.mtp.owed_first] == word
		&& m.mtp.owed_on[m.mtp.owed_first] == endpoint {
		m.mtp.owed_first = (m.mtp.owed_first + 1) % 64
		m.mtp.owed_count--
		return
	}
	if endpoint != 0 {
		m.mtp_answer(word, endpoint)
		return
	}
	kind := (word >> 52) & 0xff
	match kind {
		2 { m.mtp_agree(word) }
		5 { m.mtp_start(word) }
		6 { m.mtp_wake(word) }
		8 { m.mtp_map_reply(word) }
		11 { m.mtp_ap(word) }
		else { m.protest('a management message that is none: ${word:x}') }
	}
}

// The state the AP wants the coprocessor in: INIT, and once.
fn (mut m Machine) mtp_wake(word u64) {
	if word != 0x0060_0000_0000_0220 || m.mtp.woken {
		m.protest('its power is asked to be ${word:x}')
	}
	m.mtp.woken = true
	if !m.mtp.greeted && m.mtp.found == .asleep {
		m.later(m.mtp.latency, .greet, 0, 0, 0)
	}
	m.mtp_settle_power()
}

fn (mut m Machine) mtp_greet() {
	m.mtp.greeted = true
	if !m.mtp.no_hello {
		m.mtp_send(0x0010_0000_0000_0000 | u64(m.mtp.newest) << 16 | u64(m.mtp.oldest), 0)
	}
}

fn (mut m Machine) mtp_agree(word u64) {
	want := if m.mtp.newest < 12 { m.mtp.newest } else { u32(12) }
	if word != 0x0020_0000_0000_0000 | u64(want) << 16 | u64(want) || !m.mtp.greeted
		|| m.mtp.agreed != 0 || m.mtp.no_hello {
		m.protest('the hello is answered with ${word:x}')
	}
	m.mtp.agreed = want
	if !m.mtp.no_map {
		m.later(m.mtp.latency, .map, 0, 0, 0)
	}
}

fn (mut m Machine) mtp_map(part int) {
	last := part == m.mtp.parts.len - 1
	m.mtp_send(0x0080_0000_0000_0000 | (m.mtp.parts[part] & 0x7_ffff_ffff) | if last {
		u64(1) << 51
	} else {
		u64(0)
	}, 0)
}

fn (mut m Machine) mtp_map_reply(word u64) {
	if m.mtp.mapped >= m.mtp.parts.len {
		m.protest('the endpoint map is answered once more: ${word:x}')
		return
	}
	part := m.mtp.parts[m.mtp.mapped]
	last := m.mtp.mapped == m.mtp.parts.len - 1
	want := 0x0080_0000_0000_0000 | (part & 0x7_0000_0000) | if last {
		u64(1) << 51
	} else {
		u64(1)
	}
	if word != want {
		m.protest('part ${m.mtp.mapped} of the map is answered with ${word:x}')
	}
	m.mtp.mapped++
	if !last {
		m.later(m.mtp.latency, .map, u64(m.mtp.mapped), 0, 0)
	} else if m.mtp.power_first || m.mtp_expected().len == 0 {
		m.mtp_settle_power()
	}
}

// The system endpoints that Linux starts, of those that there are, in their order.
fn (m &Machine) mtp_expected() []u32 {
	mut all := u32(0)
	for part in m.mtp.parts {
		if part >> 32 == 0 {
			all |= u32(part)
		}
	}
	mut result := []u32{}
	for endpoint in [u32(1), 2, 3, 4, 8, 10] {
		if all & (u32(1) << endpoint) != 0 {
			result << endpoint
		}
	}
	return result
}

fn (mut m Machine) mtp_start(word u64) {
	expected := m.mtp_expected()
	next := m.mtp.started.len
	if m.mtp.mapped != m.mtp.parts.len || next >= expected.len
		|| word != 0x0050_0000_0000_0002 | u64(expected[next]) << 32 {
		m.protest('an endpoint is started: ${word:x}, number ${next}')
	}
	m.mtp.started << u32(word >> 32) & 0xff
	if m.mtp.started.len == expected.len && !m.mtp.power_first {
		m.later(m.mtp.latency, .buffers, 0, 0, 0)
	}
}

// Asks for its buffers one after the other, and is up when it has them.
fn (mut m Machine) mtp_buffers() {
	for m.mtp.asked < m.mtp.wants.len {
		want := m.mtp.wants[m.mtp.asked]
		m.mtp.asked++
		m.mtp_send(request_of(want), want.endpoint)
		if want.address == 0 {
			return
		}
		m.mtp.answered++
	}
	m.mtp_settle_power()
}

pub fn request_of(want Want) u64 {
	if want.endpoint == 8 {
		return u64(1) << 56 | want.size << 36 | want.address >> 12
	}
	return u64(1) << 52 | (want.size >> 12) << 44 | want.address
}

// An answer on a system endpoint: the address of a buffer.
fn (mut m Machine) mtp_answer(word u64, endpoint u32) {
	if m.mtp.asked == 0 || m.mtp.asked == m.mtp.answered {
		m.protest('endpoint ${endpoint} is sent ${word:x}')
		return
	}
	want := m.mtp.wants[m.mtp.asked - 1]
	mut address := word & 0xfff_ffff_ffff
	mut size := ((word >> 44) & 0xff) << 12
	mut kind := word >> 52
	if endpoint == 8 {
		address = (word & 0xf_ffff_ffff) << 12
		size = (word >> 36) & 0xfffff
		kind = word >> 56
	}
	if want.endpoint != endpoint || kind != 1 || size != want.size {
		m.protest('endpoint ${endpoint} is given ${word:x}')
		return
	}
	if address < window_at || address - window_at > window_length - size || address & 0xfff != 0 {
		m.protest('endpoint ${endpoint} is given ${address:x}, which is not in the window')
		return
	}
	for i in 0 .. m.mtp.given_count {
		g := m.mtp.given[i]
		if address < g.address + g.size && g.address < address + size {
			m.protest('the buffers of endpoints ${g.endpoint} and ${endpoint} overlap')
		}
	}
	m.mtp.given[m.mtp.given_count] = Given{endpoint, address, size}
	m.mtp.given_count++
	m.check_memory(address, size)
	m.mtp.answered++
	m.later(m.mtp.latency, .buffers, 0, 0, 0)
}

// The buffer is the driver's memory, all of it, zeroed, and can be written.
fn (mut m Machine) check_memory(address u64, size u64) {
	for at := u64(0); at < size; at += 0x1000 {
		physical := m.translate(0, address + at)
		if physical < memory_at || physical >= memory_at + m.memory_length {
			m.protest('${address + at:x} is ${physical:x} to the DART')
			return
		}
		p := unsafe { &u64(m.memory + (physical - memory_at)) }
		if unsafe { *p } != 0 {
			m.protest('the buffer at ${address + at:x} is not zeroed')
			return
		}
		unsafe {
			*p = 0xfeed
		}
	}
}

fn (mut m Machine) mtp_settle_power() {
	ready := m.mtp.woken && m.mtp.mapped == m.mtp.parts.len
		&& (m.mtp.power_first || (m.mtp.started.len == m.mtp_expected().len
			&& m.mtp.asked == m.mtp.wants.len && m.mtp.answered == m.mtp.wants.len))
	if ready && !m.mtp.powered && !m.mtp.no_power {
		m.mtp.powered = true
		m.later(m.mtp.latency, .power, 0, 0, 0)
	}
}

fn (mut m Machine) mtp_power() {
	m.mtp_send(0x0070_0000_0000_0000 | m.mtp.iop, 0)
}

fn (mut m Machine) mtp_ap(word u64) {
	if word != 0x00b0_0000_0000_0020 || m.mtp.on || !m.mtp.powered {
		m.protest('our power is told as ${word:x}')
	}
	m.mtp.on = true
	if !m.mtp.no_ap {
		m.later(m.mtp.latency, .send, 0x00b0_0000_0000_0000 | m.mtp.ap, 0, 0)
		m.later(m.mtp.latency * 2, .talk, 0, 0, 0)
	}
}
