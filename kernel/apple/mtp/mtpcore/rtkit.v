// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The MTP's CPU and the RTKit session with its firmware, which iBoot has put into its
// SRAM: Linux's soc/apple/rtkit-helper.c for what an "apple,t6050-mtp" is started with,
// soc/apple/rtkit.c for the protocol, mailbox.c's register layout as m1n1 src/asc.c has it
// (all GPL-2.0-only OR MIT). Whether iBoot leaves the CPU running does not matter: the
// run bit is written and the same message wakes a firmware that sleeps and waits for one
// that only now begins.
//
// A message is taken from the mailbox only when there is room to answer it, and each
// needs one answer at most. The endpoints that the last part of the map calls for are
// started one by one in the same way. So nothing here waits but what start() does.
module mtpcore

const asc_control = u64(0x44)
const asc_status = u64(0x48)
const asc_run = u32(0x10)

// The mailbox: what we send, and what the MTP does.
const mailbox_outgoing = u64(0x110)
const mailbox_incoming = u64(0x114)
const mailbox_full = u32(1) << 16
const mailbox_empty = u32(1) << 17
const mailbox_send0 = u64(0x800)
const mailbox_send1 = u64(0x808)
const mailbox_receive0 = u64(0x830)
const mailbox_receive1 = u64(0x838)

const endpoint_management = u32(0)
const endpoint_crash = u32(1)
const endpoint_syslog = u32(2)
const endpoint_ioreport = u32(4)
const endpoint_oslog = u32(8)
// Crash log, syslog, debug, IOReport, OSLog and TraceKit: those Linux starts.
const system_endpoints = u32(0x51e)

const management_hello = u32(1)
const management_hello_reply = u32(2)
const management_start = u32(5)
const management_iop_power = u32(6)
const management_iop_power_ack = u32(7)
const management_map = u32(8)
const management_ap_power = u32(11)

const power_on = u64(0x20)
const power_init = u64(0x220)

const version_oldest = u32(11)
const version_newest = u32(12)

const map_last = u64(1) << 51
const map_more = u64(1)
const start_flag = u64(2)

const buffer_request = u32(1)
const syslog_message = u32(5)
const ioreport_one = u32(8)
const ioreport_two = u32(12)
const oslog_counter = u32(2)
// What an OSLog counter has nothing in, if it is of the one channel that has a buffer.
const oslog_reserved = u64(0xffffff) << 32

// A crash log begins with this, and so does what comes after its last entry.
const crash_log = u32(0x434c4845) // CLHE
const crash_string = u32(0x43737472) // Cstr
const crash_entries = 64

// What the firmware can have printed over and over, it can this often.
const told_at_most = u32(8)

const handshake_us = 1000000
const send_us = 500000
const start_messages = 64
const poll_messages = 16

struct Buffer {
mut:
	size u64
	// As the MTP addresses it.
	address u64
	// The firmware put it there, and is not answered.
	placed bool
}

struct Rtkit {
mut:
	version   u32
	endpoints [8]u32
	// The map has come to its end, and these are still to be started.
	starting u32
	ended    bool
	mapped   bool
	iop      u32
	ap       u32
	iop_told bool
	ap_told  bool
	buffers  [9]Buffer
	// Bytes of the memory for the MTP that are given out.
	used u64
	// A message that came while there was no room for the answer.
	held          bool
	held_word     u64
	held_endpoint u32
	refused       u32
}

enum Awaited {
	room
	map
	iop
	ap
}

fn management(kind u32, argument u64) u64 {
	return u64(kind) << 52 | argument
}

// Whether a message can be sent.
fn (c &Core) room() bool {
	return c.read32(c.board.mailbox + mailbox_outgoing) & mailbox_full == 0
}

// The second word sends it. Only with room() before.
fn (c &Core) post(endpoint u32, word u64) {
	c.sync()
	c.write64(c.board.mailbox + mailbox_send0, word)
	c.write64(c.board.mailbox + mailbox_send1, u64(endpoint))
}

// The message says that the firmware has crashed. Its first on that endpoint asks for a
// buffer, the next says that it is written. A firmware that never announced the endpoint
// only ever says that.
fn (c &Core) is_crash(endpoint u32, word u64) bool {
	return endpoint == endpoint_crash && u32(word >> 52) & 0xff == buffer_request
		&& (c.rtkit.endpoints[0] & (u32(1) << endpoint_crash) == 0
			|| c.rtkit.buffers[endpoint_crash].size != 0)
}

// Take up to `limit` messages of the MTP's.
fn (mut c Core) pump(limit int) {
	for _ in 0 .. limit {
		if c.dead {
			return
		}
		room := c.room()
		if room && c.rtkit.starting != 0 {
			mut endpoint := u32(0)
			for c.rtkit.starting & (u32(1) << endpoint) == 0 {
				endpoint++
			}
			c.rtkit.starting &= ~(u32(1) << endpoint)
			c.post(endpoint_management, management(management_start, u64(endpoint) << 32 | start_flag))
			continue
		}
		if room && c.rtkit.ended {
			c.rtkit.mapped = true
		}
		if !c.rtkit.held {
			if c.read32(c.board.mailbox + mailbox_incoming) & mailbox_empty != 0 {
				return
			}
			c.rtkit.held_word = c.read64(c.board.mailbox + mailbox_receive0)
			c.rtkit.held_endpoint = u32(c.read64(c.board.mailbox + mailbox_receive1) & 0xff)
			c.rtkit.held = true
			// What a message tells of in memory is read after the message.
			c.sync()
		}
		// Without room for an answer only this one is heard.
		if !room && !c.is_crash(c.rtkit.held_endpoint, c.rtkit.held_word) {
			return
		}
		c.rtkit.held = false
		c.message(c.rtkit.held_endpoint, c.rtkit.held_word)
	}
}

fn (mut c Core) message(endpoint u32, word u64) {
	kind := u32(word >> 52) & 0xff
	match endpoint {
		endpoint_management {
			c.manage(kind, word)
		}
		endpoint_crash {
			if c.is_crash(endpoint, word) {
				c.stage = .crashed
				c.fail('its firmware', 0, word)
			} else if kind == buffer_request {
				c.give_buffer(endpoint, word)
			}
		}
		endpoint_syslog {
			if kind == buffer_request {
				c.give_buffer(endpoint, word)
			} else if kind == syslog_message {
				c.post(endpoint, word)
			}
		}
		endpoint_ioreport {
			if kind == buffer_request {
				c.give_buffer(endpoint, word)
			} else if kind == ioreport_one || kind == ioreport_two {
				c.post(endpoint, word)
			}
		}
		endpoint_oslog {
			what := u32(word >> 56)
			if what == buffer_request {
				c.give_buffer(endpoint, word)
			} else if what == oslog_counter && c.rtkit.buffers[endpoint_oslog].size != 0
				&& word & oslog_reserved == 0 {
				c.post(endpoint, word)
			}
		}
		else {}
	}
}

fn (mut c Core) manage(kind u32, word u64) {
	match kind {
		management_hello {
			oldest := u32(word & 0xffff)
			newest := u32(word >> 16) & 0xffff
			version := if newest < version_newest { newest } else { version_newest }
			if oldest > version_newest || newest < version_oldest || version < oldest {
				c.fail('a protocol that is not known', 0, word)
				return
			}
			c.rtkit.version = version
			c.post(endpoint_management, management(management_hello_reply, u64(version) << 16 | u64(version)))
		}
		management_map {
			group := u32(word >> 32) & 7
			c.rtkit.endpoints[group] |= u32(word)
			last := word & map_last != 0
			c.post(endpoint_management, management(management_map, u64(group) << 32 | if last {
				map_last
			} else {
				map_more
			}))
			if last {
				c.rtkit.starting = c.rtkit.endpoints[0] & system_endpoints
				c.rtkit.ended = true
			}
		}
		management_iop_power_ack {
			c.rtkit.iop = u32(word & 0xffff)
			c.rtkit.iop_told = true
		}
		management_ap_power {
			c.rtkit.ap = u32(word & 0xffff)
			c.rtkit.ap_told = true
		}
		else {}
	}
}

// A buffer for a system endpoint: the firmware names one in its SRAM, which needs no
// answer, or asks for one, which it is told the address of. An unanswered request is not
// the end of it here (nor in Linux): what waits for the firmware will tell.
fn (mut c Core) give_buffer(endpoint u32, word u64) {
	// The fields are not shifted alike, which is right as it is.
	mut size := ((word >> 44) & 0xff) << 12
	mut address := word & 0xfffffffffff
	if endpoint == endpoint_oslog {
		size = (word >> 36) & 0xfffff
		address = (word & 0xfffffffff) << 12
	}
	mut b := unsafe { &c.rtkit.buffers[endpoint] }
	if size == 0 {
		c.refuse_buffer(endpoint, word)
		return
	}
	if b.size != 0 {
		// What the firmware may still use is neither moved nor changed. The same once
		// more is answered as before.
		if size != b.size || (address != b.address && (address != 0 || b.placed)) {
			c.refuse_buffer(endpoint, word)
			return
		}
	} else if address != 0 {
		if address < c.board.sram || size > c.board.sram_size
			|| address - c.board.sram > c.board.sram_size - size {
			c.refuse_buffer(endpoint, word)
			return
		}
		b.size = size
		b.address = address
		b.placed = true
		c.note(.buffer, u64(endpoint), address, size)
	} else {
		bytes := (size + dart_page - 1) & ~(dart_page - 1)
		if !c.dart.mapped || bytes > c.board.memory_size - c.rtkit.used {
			c.refuse_buffer(endpoint, word)
			return
		}
		b.size = size
		b.address = c.board.dva + c.rtkit.used
		b.placed = false
		c.rtkit.used += bytes
		c.note(.buffer, u64(endpoint), b.address, size)
	}
	if b.placed {
		return
	}
	mut answer := (u64(buffer_request) << 52) | ((b.size >> 12) << 44) | b.address
	if endpoint == endpoint_oslog {
		answer = (u64(buffer_request) << 56) | (b.size << 36) | (b.address >> 12)
	}
	c.post(endpoint, answer)
}

fn (mut c Core) refuse_buffer(endpoint u32, word u64) {
	if c.rtkit.refused < told_at_most {
		c.rtkit.refused++
		c.note(.no_buffer, u64(endpoint), word, 0)
	}
}

// The word at an offset of the buffer for the crash log, wherever that is.
fn (c &Core) crash_word(offset u64) u32 {
	b := unsafe { &c.rtkit.buffers[endpoint_crash] }
	if b.placed {
		return c.read32(c.board.sram_registers + (b.address - c.board.sram) + offset)
	}
	return le32(unsafe { &u8(c.board.memory) + (b.address - c.board.dva) + offset })
}

// What the firmware says it crashed over, the first text in its log (m1n1 src/rtkit.c,
// rtkit_crashed): nothing if there is no log, or no text in it.
pub fn (c &Core) crash_text(out &u8, capacity u32) u32 {
	b := unsafe { &c.rtkit.buffers[endpoint_crash] }
	if b.size < 64 || (b.placed && (c.board.sram_registers == 0 || b.address & 3 != 0))
		|| c.crash_word(0) != crash_log {
		return 0
	}
	mut at := u64(32)
	for _ in 0 .. crash_entries {
		if at + 20 > b.size {
			return 0
		}
		kind := c.crash_word(at)
		length := u64(c.crash_word(at + 12))
		if kind == crash_log || length < 16 || length & 3 != 0 || length > b.size - at {
			return 0
		}
		if kind != crash_string {
			at += length
			continue
		}
		mut used := u32(0)
		for where := at + 20; where < at + length && used < capacity; where++ {
			letter := u8(c.crash_word(where & ~u64(3)) >> (8 * (where & 3)))
			if letter == 0 {
				break
			}
			unsafe {
				out[used] = if letter >= 32 && letter < 127 { letter } else { u8(32) }
			}
			used++
		}
		return used
	}
	return 0
}

fn (c &Core) reached(what Awaited) bool {
	return match what {
		.room { c.room() }
		.map { c.rtkit.mapped }
		.iop { c.rtkit.iop_told }
		.ap { c.rtkit.ap_told }
	}
}

// In start() only.
fn (mut c Core) wait(what Awaited, text string, us u64) bool {
	start := c.now()
	for {
		if what != .room {
			c.pump(start_messages)
		}
		if c.dead {
			return false
		}
		if c.reached(what) {
			return true
		}
		waited := c.now() - start
		if waited >= us {
			register := c.board.mailbox + if what == .room {
				mailbox_outgoing
			} else {
				mailbox_incoming
			}
			return c.fail(if what == .map && c.rtkit.version != 0 { 'no endpoints' } else { text },
				register, u64(c.read32(register)))
		}
		c.pause(waited)
	}
	return false
}

fn (mut c Core) send(endpoint u32, word u64, text string) bool {
	if !c.wait(.room, text, send_us) {
		return false
	}
	c.post(endpoint, word)
	return true
}

fn (mut c Core) boot() bool {
	c.stage = .processor
	control := c.read32(c.board.asc + asc_control)
	c.note(.processor, u64(control), u64(c.read32(c.board.asc + asc_status)), 0)
	// What it has sent already, to whoever was here before, if it has run.
	if control & asc_run != 0 {
		c.pump(start_messages)
		if c.dead {
			return false
		}
	}
	c.write32(c.board.asc + asc_control, asc_run)
	c.stage = .hello
	// Not one that was told before.
	c.rtkit.iop_told = false
	if !c.send(endpoint_management, management(management_iop_power, power_init),
		'it takes no message') {
		return false
	}
	if !c.wait(.map, 'no hello', handshake_us) {
		return false
	}
	c.note(.hello, u64(c.rtkit.version), u64(c.rtkit.endpoints[0]), 0)
	c.stage = .power
	if !c.wait(.iop, 'its power is not told', handshake_us) {
		return false
	}
	c.rtkit.ap_told = false
	if !c.send(endpoint_management, management(management_ap_power, power_on), 'it takes no message') {
		return false
	}
	if !c.wait(.ap, 'ours is not acknowledged', handshake_us) {
		return false
	}
	if u64(c.rtkit.ap) != power_on {
		return c.fail('ours is acknowledged otherwise', 0, u64(c.rtkit.ap))
	}
	c.note(.power, u64(c.rtkit.iop), u64(c.rtkit.ap), 0)
	return true
}
