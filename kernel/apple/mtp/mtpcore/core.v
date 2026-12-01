// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The built-in keyboard of an M5 Pro or Max, which hangs on a coprocessor, the MTP. This
// is the part without a kernel: every register, delay and barrier goes through Hardware,
// every address through Board, so that tests/apple-mtp can be the machine.
//
// What is done, and in which order, is from
//   m1n1   src/dapf.c (MIT and GPL-2.0-only): the address filter of the MTP's DART, which
//          the boot loader programs on Linux's behalf (dapf.v),
//   Linux  apple-dart.c, io-pgtable-dart.c (GPL-2.0-only): the DART (dart.v),
//   Linux  soc/apple/rtkit-helper.c and rtkit.c, m1n1 src/rtkit.c and src/asc.c
//          (GPL-2.0-only OR MIT): the start of the coprocessor (rtkit.v),
//   Linux  soc/apple/dockchannel.c (GPL-2.0-only OR MIT): the FIFO (fifo.v),
//   Linux  hid/dockchannel-hid/dockchannel-hid.c (GPL-2.0 OR MIT): the transport over it
//          (transport.v),
// all as of the asahi/omarchy branches that run on the T6050. A key's report is decoded
// where the M1's is (apple/spi_keyboard/spicore), so both keyboards type the same.
//
// start() may wait and belongs to one thread. poll() then does everything else, never
// waits, and does a bounded amount of work for whatever the MTP sends. Neither allocates.
module mtpcore

import apple.spi_keyboard.spicore

pub struct Hardware {
pub mut:
	context voidptr
	read32  fn (voidptr, u64) u32  = unsafe { nil }
	read64  fn (voidptr, u64) u64  = unsafe { nil }
	write32 fn (voidptr, u64, u32) = unsafe { nil }
	write64 fn (voidptr, u64, u64) = unsafe { nil }
	now_us  fn (voidptr) u64       = unsafe { nil }
	// The first keeps the CPU, the second may give it to somebody else: start() only.
	delay_us fn (voidptr, u32) = unsafe { nil }
	sleep_ms fn (voidptr, u32) = unsafe { nil }
	// What memory was written is seen by the device before what is written next, and
	// what the device wrote before what was read last is read after it.
	barrier fn (voidptr) = unsafe { nil }
	// There is a note to take. Called while start() is at work, so that a step that ends
	// the machine is not what hides the ones before it. What poll() notes is taken after.
	told fn (voidptr) = unsafe { nil }
}

// Where everything is, as Hardware takes addresses.
pub struct Board {
pub mut:
	// The control block of the MTP's CPU, and its mailbox.
	asc     u64
	mailbox u64
	// Its DART, the DART's address filter, and what the tree says is in that.
	dart          u64
	dart_span     u64
	filter        u64
	filter_span   u64
	filter_list   &u8 = unsafe { nil }
	filter_length u32
	stream        u32
	// The addresses the DART translates for the MTP.
	dva      u64
	dva_size u64
	// Memory for the DART's tables and for the MTP: aligned to 16 KiB, to the CPU and to
	// the DART. Both are zeroed here.
	tables         voidptr
	tables_address u64
	tables_size    u64
	memory         voidptr
	memory_address u64
	memory_size    u64
	// The SRAM the MTP runs from, as it is addressed by both, and where it is read.
	sram           u64
	sram_size      u64
	sram_registers u64
	// The interrupts of the FIFO, its data registers, and how much it holds.
	interrupts u64
	fifo       u64
	fifo_size  u32
	// Which bits of how much room there is in it are that.
	free_mask u32
	// What is received until a frame is complete: frame_bytes of it.
	buffer      &u8 = unsafe { nil }
	buffer_size u32
	// There is an STM, which is asked for the IDs before the keyboard is enabled.
	has_stm bool
}

pub enum Stage {
	none
	board
	filter
	translation
	processor
	hello
	power
	transport
	keyboard
	running
	crashed
}

pub fn stage_name(stage Stage) string {
	return match stage {
		.none { 'nothing' }
		.board { 'what the tree says' }
		.filter { 'the address filter' }
		.translation { 'the DART' }
		.processor { 'the start of the CPU' }
		.hello { 'the RTKit handshake' }
		.power { 'the RTKit power states' }
		.transport { 'the HID transport' }
		.keyboard { 'the keyboard' }
		.running { 'typing' }
		.crashed { 'a crash of the MTP' }
	}
}

// Where it ended and over what: the register as Hardware was given it (or 0 where there
// is none), what it read (or the message or code it ended with), and during which stage.
pub struct Stop {
pub mut:
	stage   Stage
	what    string
	address u64
	value   u64
}

// Steps reached, for whoever prints them.
pub enum Event {
	nothing
	// The filter is set: entries, how many of those do not read back, 1 if it is locked
	filter
	// The DART translates: version, levels, where the memory is
	translation
	// The DART is locked and left as it was: what PROTECT reads
	locked
	// The CPU as it was found: control, status
	processor
	// The MTP said hello: the version agreed on, the endpoints of its first group
	hello
	// It has a buffer: endpoint, address, bytes
	buffer
	// It has not got one: endpoint, message
	no_buffer
	// Both sides are on: its state, ours
	power
	// An interface is announced: number, kind, bytes of HID descriptor
	announced
	// What STM says: vendor, product, version
	stm
	// Or not: 1 refused, 2 unanswered, 3 not ready in time, 4 no ID; the code
	no_stm
	// The keyboard is enabled, says it is ready, or has not for two seconds
	enabled
	ready
	not_ready
	// The first key
	typed
	// Nobody has announced a keyboard yet: bytes received, good frames, bytes dropped
	silence
	// The MTP asked for a pin: interface, pin, command
	pin
	// It ended: see Core.stop
	stopped
}

pub struct Note {
pub mut:
	event Event
	a     u64
	b     u64
	c     u64
}

const notes = 32

@[heap]
pub struct Core {
pub mut:
	hw      Hardware
	board   Board
	stop    Stop
	stage   Stage
	decoder spicore.Decoder
	// start() is through, and poll() has something to do.
	started bool
	// The MTP is not talked to any more.
	dead bool
mut:
	dart       Dart
	rtkit      Rtkit
	fifo       Fifo
	faces      [16]Interface
	transport  Transport
	released   bool
	report     [10]u8
	notes      [32]Note
	note_first u32
	note_count u32
}

fn (mut c Core) note(event Event, a u64, b u64, third u64) {
	if c.note_count >= u32(notes) {
		return
	}
	slot := unsafe { &c.notes[(c.note_first + c.note_count) % u32(notes)] }
	unsafe {
		slot.event = event
		slot.a = a
		slot.b = b
		slot.c = third
	}
	c.note_count++
	if !c.started && c.hw.told != unsafe { nil } {
		c.hw.told(c.hw.context)
	}
}

// The oldest step that has not been told yet.
pub fn (mut c Core) take_note(mut into Note) bool {
	if c.note_count == 0 {
		return false
	}
	slot := unsafe { &c.notes[c.note_first] }
	into.event = slot.event
	into.a = slot.a
	into.b = slot.b
	into.c = slot.c
	c.note_first = (c.note_first + 1) % u32(notes)
	c.note_count--
	return true
}

// Something went wrong that the MTP can be left running with.
fn (mut c Core) problem(what string, address u64, value u64) bool {
	if c.stop.what.len == 0 {
		c.stop.stage = c.stage
		c.stop.what = what
		c.stop.address = address
		c.stop.value = value
		c.note(.stopped, 0, 0, 0)
	}
	return false
}

// And something it cannot: from here on it is not touched.
fn (mut c Core) fail(what string, address u64, value u64) bool {
	if !c.dead {
		c.dead = true
		c.stop.what = ''
		// There is room for this one whatever nobody has read yet.
		if c.note_count >= u32(notes) {
			c.note_count = u32(notes) - 1
		}
		c.problem(what, address, value)
	}
	return false
}

@[inline]
fn (c &Core) read32(address u64) u32 {
	return c.hw.read32(c.hw.context, address)
}

@[inline]
fn (c &Core) read64(address u64) u64 {
	return c.hw.read64(c.hw.context, address)
}

@[inline]
fn (c &Core) write32(address u64, value u32) {
	c.hw.write32(c.hw.context, address, value)
}

@[inline]
fn (c &Core) write64(address u64, value u64) {
	c.hw.write64(c.hw.context, address, value)
}

@[inline]
fn (c &Core) now() u64 {
	return c.hw.now_us(c.hw.context)
}

@[inline]
fn (c &Core) sync() {
	c.hw.barrier(c.hw.context)
}

// Let a little time pass while something is waited for, in start(). Short waits keep the
// CPU; one that has taken 2 ms gives it away in between.
fn (c &Core) pause(waited u64) {
	if waited < 2000 {
		c.hw.delay_us(c.hw.context, 10)
	} else {
		c.hw.sleep_ms(c.hw.context, 1)
	}
}

fn le16(p &u8) u32 {
	return unsafe { u32(p[0]) | u32(p[1]) << 8 }
}

fn le32(p &u8) u32 {
	return unsafe { u32(p[0]) | u32(p[1]) << 8 | u32(p[2]) << 16 | u32(p[3]) << 24 }
}

fn le64(p &u8) u64 {
	return unsafe { u64(le32(p)) | u64(le32(p + 4)) << 32 }
}

fn clear_memory(memory voidptr, bytes u64) {
	words := unsafe { &u64(memory) }
	for i := u64(0); i < bytes / 8; i++ {
		unsafe {
			words[i] = 0
		}
	}
}

fn (c &Core) board_valid() bool {
	b := unsafe { &c.board }
	aligned := (b.asc | b.mailbox | b.dart | b.filter | b.interrupts | b.fifo) & 3 == 0
	return aligned && b.asc != 0 && b.mailbox != 0 && b.dart != 0 && b.filter != 0
		&& b.interrupts != 0 && b.fifo != 0 && b.fifo_size >= 64 && b.fifo_size <= 0x10000
		&& b.fifo_size & 3 == 0 && b.free_mask >= b.fifo_size && b.buffer != unsafe { nil }
		&& b.buffer_size >= frame_bytes
		&& b.tables != unsafe { nil } && u64(b.tables) & 7 == 0 && b.tables_address != 0
		&& b.tables_address & (dart_page - 1) == 0
		&& b.tables_size >= u64(table_pages) * dart_page && b.memory != unsafe { nil }
		&& u64(b.memory) & 7 == 0 && b.memory_address != 0
		&& b.memory_address & (dart_page - 1) == 0 && b.memory_size != 0
		&& b.memory_size & (dart_page - 1) == 0 && b.memory_size <= dart_window_size
		&& b.dva != 0 && b.dva & (dart_page - 1) == 0 && b.dva_size >= b.memory_size
		&& b.dva <= ~u64(0) - b.dva_size && b.sram != 0 && b.sram_size != 0
		&& b.sram <= ~u64(0) - b.sram_size
}

// Bring the MTP up, as far as Linux does before its HID transport has anything to say:
// the filter and the DART it reaches the rest of the machine through, its CPU, and the
// RTKit session with it. May wait, for a few seconds if the MTP does not answer. Once.
pub fn (mut c Core) start() bool {
	if c.stage != .none {
		return false
	}
	c.stage = .board
	if !c.board_valid() {
		return c.fail('the plan', 0, 0)
	}
	spicore.reset_input(&c.decoder)
	if !c.set_filter() || !c.translate() {
		return false
	}
	// Nobody here takes the FIFO's interrupts (dockchannel.c, dockchannel_probe).
	c.write32(c.board.interrupts + fifo_irq_mask, 0)
	c.write32(c.board.interrupts + fifo_irq_flag, 0xffffffff)
	if !c.boot() {
		return false
	}
	c.stage = .transport
	c.transport.since = c.now()
	c.transport.stm_since = c.transport.since
	c.faces[interface_comm].kind = .comm
	c.transport.id_ready = !c.board.has_stm
	c.started = true
	return true
}

// Everything after that. Returns the bytes typed, which go to `out`; mode 1 is the
// cursor keys' application mode, mode 2 asks for key events (spicore.accept_report).
pub fn (mut c Core) poll(out &u8, capacity u32, mode i32) u32 {
	if !c.started || c.released || out == unsafe { nil } {
		return 0
	}
	now := c.now()
	mut used := u32(0)
	c.pump(poll_messages)
	if !c.dead {
		c.receive(now)
	}
	if !c.dead {
		used = c.parse(out, capacity, mode, now)
	}
	if !c.dead {
		c.advance(now)
	}
	if c.dead {
		// With enough room for it, or in the next call.
		if used == 0 || capacity - used >= report_room {
			used += c.release(unsafe { out + used }, capacity - used, mode, now)
		}
		return used
	}
	used += u32(spicore.repeat_key(&c.decoder, now, mode, unsafe { out + used }, uint(capacity - used)))
	return used
}

// The way the keyboard ends: every key that is down is let go of, so that nothing goes
// on repeating or being held.
fn (mut c Core) release(out &u8, capacity u32, mode i32, now u64) u32 {
	c.released = true
	for i in 0 .. 10 {
		c.report[i] = 0
	}
	c.report[0] = report_keys
	used := u32(spicore.accept_report(&c.decoder, &c.report[0], now, mode, out, uint(capacity)))
	spicore.reset_input(&c.decoder)
	return used
}

pub fn (c &Core) has_notes() bool {
	return c.note_count != 0
}

pub fn (c &Core) caps_lock() bool {
	return c.decoder.caps != 0
}

// The registers that say most about an MTP that does not answer.
pub struct Condition {
pub:
	control  u32
	status   u32
	outgoing u32
	incoming u32
	// What the DART refused the MTP, if anything: how, and at which address.
	refused       bool
	refused_how   u32
	refused_where u64
	// What came over the FIFO: bytes, good frames, and bytes of none.
	received u64
	good     u64
	dropped  u64
}

pub fn (c &Core) condition() Condition {
	refused := c.dart.version >= 0x0202 && c.dart_read(dart_exception + 4 * u64(c.board.stream / 32)) & (u32(1) << (c.board.stream % 32)) != 0
	block := dart_stream_error + 0x40 * u64(c.board.stream)
	return Condition{
		received:      c.fifo.received
		good:          c.fifo.good
		dropped:       c.fifo.dropped
		refused:       refused
		refused_how:   if refused { c.dart_read(block) } else { u32(0) }
		refused_where: if refused {
			u64(c.dart_read(block + 8)) | u64(c.dart_read(block + 12)) << 32
		} else {
			u64(0)
		}
		control:       c.read32(c.board.asc + asc_control)
		status:        c.read32(c.board.asc + asc_status)
		outgoing:      c.read32(c.board.mailbox + mailbox_outgoing)
		incoming:      c.read32(c.board.mailbox + mailbox_incoming)
	}
}
