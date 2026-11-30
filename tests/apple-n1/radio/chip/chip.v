// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// A model of Apple's N1, written from the Linux driver (n1-centauri_pci.c,
// n1-centauri_ipc.c and n1-centauri_wifi.c, the device seen from its driver's side) and
// not from kernel/apple/n1/radio, of which it uses nothing: what a message or a ring
// looks like is written here a second time. Whatever the driver does that the
// reference does not is a complaint (Chip.fails), and so is an access to memory or to a
// function that is not there.
//
// This file is the bus: the functions, their memory and the clock.
module chip

import apple.n1.bus

#include <stdlib.h>
#include <string.h>

fn C.posix_memalign(memory &voidptr, alignment uint, size uint) i32
fn C.memset(voidptr, i32, uint) voidptr
fn C.memcmp(voidptr, voidptr, uint) i32
fn C.memcpy(voidptr, voidptr, uint) voidptr
fn C.free(voidptr)
fn C.memmem(voidptr, uint, voidptr, uint) voidptr

pub const zero_page = [4096]u8{}

pub struct Region {
pub:
	function int
	address  u64
	size     u64
pub mut:
	cpu &u8 = unsafe { nil }
}

enum What {
	image_answer
	loader_waits
	control_runs
	control_greets
	control_ready
	control_messages
	hello
	alpha_runs
	alpha_greets
	alpha_ready
	alpha_messages
	commands
	packet
	sent
	reread
	lost
}

struct Due {
	at    u64
	what  What
	ring  int
	bytes []u8
	value u32
}

pub struct ControlRing {
pub mut:
	open    bool
	address u64
	footer  u32
	tail    u16
	head    u16
}

// A transfer ring of Alpha's.
@[heap]
pub struct Ring {
pub mut:
	open   bool
	base   u64
	size   u16
	stride u64
	cursor u16  // what the device has taken
	seen   u16  // the head when the driver last made its writes visible
	copy   []u8 // of the descriptors, then
	ahead  []u8 // of what the next descriptor points at
	slot   u16  // which one that is
}

@[heap]
pub struct Chip {
pub mut:
	time  u64 = 1000000
	turns u64
	// The clock stands still.
	frozen  bool
	fails   []string
	regions []Region
	due     []Due

	// What the machine is like.
	image    []u8
	platform u32  = 0x000e6050
	mac      []u8 = [u8(0x02), 0x11, 0x22, 0x33, 0x44, 0x55]
	needs    u32
	delay    u64 = 200 // of everything the firmware does, in microseconds

	// The bus.
	functions   int = 1
	mastered    [3]bool
	link        bool = true
	stopped     bool // the driver has said so: nothing may be touched
	barriers    u64
	mmio_reads  u64
	mmio_writes u64
	config      [3]map[u32]u32
	cycles      int
	enumerated  int
	allocations int

	// What may go wrong.
	id_control       u32 = 0x1901106b
	id_alpha         u32 = 0x1902106b
	id_beta          u32 = 0x1903106b
	first_stage      u32
	image_response   u32 = 1
	loader_stage     u32 = 4
	control_stage_ok u32 = 2
	alpha_stage_ok   u32 = 2
	hello_code       u16
	hello_length     u32 = 64
	cycle_result     int
	stage_after      u32 = 1
	enumerate_result int
	refuse_memory    int = -1
	odd_memory       int = -1
	master_refused   [3]bool
	master_stuck     [3]bool
	mute             bool // the firmware does nothing any more
	mute_at          What = .lost
	spoil_table      bool
	skip_loader      bool

	// Control.
	stage_control   u32
	response        u32
	registers       map[u32]u32
	booted          bool
	descriptor      u64
	ipc_control     u32
	context_control u64
	control_taken   u16
	control_head    u16
	rings_control   [8]ControlRing
	handed          [3]bool
	control_greeted bool
	messages_seen   int
	hello_seen      bool

	// Alpha.
	stage_alpha   u32
	ipc_alpha     u32
	context_alpha u64
	window        u64
	registers1    map[u32]u32
	alpha_taken   u16
	opened        []u16
	rings         map[int]&Ring
	index_base    [4]voidptr
	index_counts  [4]int
	nowhere       [2]u8
	heads         map[int]u16 // of the completion rings
	doorbells     map[u32]u64

	// The firmware.
	started      bool
	addressed    bool
	interface    bool
	awake        int
	lifetimes    int
	profiles     int
	power        []u8
	sequence     u16
	scans        []ScanRequest
	scanning     bool
	scan_stops   int
	scan_number  int
	joins        []Join
	reading      int // which of them the firmware is at
	associated   bool
	bss          int = -1
	leaves       int
	commands     []u32
	refuse       map[u32]u16
	silent       map[u32]bool
	channels     []u8
	capability   []u8
	reply_ring   int = 2
	scan_status  u16
	scan_silent  bool
	scan_deaf    bool
	leave_silent bool
	overruns     int

	// The air.
	aps        []Ap
	air        [][]u8 // frames the driver sent
	group      int = 1 // transmit completions are of so many frames
	tx_status  u8
	tx_hold    bool
	tx_done    u16
	tx_taken   int
	country    string
	by_country map[string][]u8
	strict     bool = true
	quiet      bool // does nothing by itself, and takes no memory to do it
}

pub fn new() &Chip {
	mut c := &Chip{}
	c.image = make_image(mut c)
	c.channels = default_channels()
	c.capability = default_capabilities()
	return c
}

pub fn (mut c Chip) free() {
	for region in c.regions {
		C.free(region.cpu)
	}
	c.regions = []
}

pub fn (mut c Chip) fail(text string) {
	if c.fails.len < 40 {
		c.fails << '${c.time}: ${text}'
	}
}

pub fn (mut c Chip) bus() bus.Bus {
	return bus.Bus{
		context:        voidptr(c)
		config_read32:  config_read32
		config_write32: config_write32
		read32:         read32
		write32:        write32
		allocate:       allocate
		master:         master
		cycle:          cycle
		enumerate:      enumerate
		barrier:        barrier
		now_us:         now_us
		wait_us:        wait_us
	}
}

fn (mut c Chip) later(after u64, what What, ring int, bytes []u8, value u32) {
	at := c.time + after
	mut i := c.due.len
	for i > 0 && c.due[i - 1].at > at {
		i--
	}
	c.due.insert(i, Due{ at: at, what: what, ring: ring, bytes: bytes, value: value })
}

fn (mut c Chip) step() {
	for c.due.len > 0 && c.due[0].at <= c.time {
		d := c.due[0]
		c.due.delete(0)
		if c.mute || (c.mute_at == d.what && d.what != .lost) {
			continue
		}
		match d.what {
			.image_answer, .loader_waits, .control_runs, .control_greets, .control_ready,
			.control_messages, .hello {
				c.control_due(d)
			}
			else {
				c.alpha_due(d)
			}
		}
	}
}

// Lets time pass without the driver.
pub fn (mut c Chip) pass(us u64) {
	c.time += us
	c.step()
}

fn now_us(context voidptr) u64 {
	mut c := unsafe { &Chip(context) }
	c.turns++
	if !c.frozen {
		c.time++
	}
	c.step()
	return c.time
}

fn wait_us(context voidptr, us u32) {
	mut c := unsafe { &Chip(context) }
	c.turns++
	if us == 0 || us > 20000 {
		c.fail('waits for ${us}')
	}
	if !c.frozen {
		c.time += us
	}
	c.step()
}

fn barrier(context voidptr) {
	mut c := unsafe { &Chip(context) }
	c.barriers++
	if c.strict {
		c.made_visible()
	}
}

fn (mut c Chip) there(function int, what string) bool {
	if c.stopped {
		c.fail('${what} of function ${function} after stop()')
		return false
	}
	if function < 0 || function >= c.functions {
		c.fail('${what} of function ${function}, which is not there')
		return false
	}
	if !c.link {
		c.fail('${what} of function ${function} without a link')
		return false
	}
	return true
}

fn config_read32(context voidptr, function int, offset u32) u32 {
	mut c := unsafe { &Chip(context) }
	if function < 3 && function >= c.functions {
		return ~u32(0)
	}
	if !c.there(function, 'configuration read') || offset & 3 != 0 || offset > 0xffc {
		return ~u32(0)
	}
	if offset == 0 {
		return [c.id_control, c.id_alpha, c.id_beta][function]
	}
	if offset == 0x34 {
		return 0x40
	}
	if offset == 0x40 {
		return 0x00035001 // power management, then
	}
	if offset in c.config[function] {
		return c.config[function][offset]
	}
	if offset == 0x50 {
		return 0x008a0005 // MSI, 64 bit, 32 vectors
	}
	return 0
}

fn config_write32(context voidptr, function int, offset u32, value u32) {
	mut c := unsafe { &Chip(context) }
	if !c.there(function, 'configuration write') {
		return
	}
	if offset !in [u32(0xf88), 0xf8c, 0xf90, 0x50, 0x54, 0x58, 0x5c] {
		c.fail('configuration write of ${value:x} at ${offset:x}')
	}
	c.config[function][offset] = value
	if offset == 0xf90 {
		c.memory_given(function)
	}
}

fn read32(context voidptr, function int, offset u32) u32 {
	mut c := unsafe { &Chip(context) }
	c.mmio_reads++
	if c.quiet {
		return c.stage_alpha
	}
	if !c.there(function, 'read') {
		return ~u32(0)
	}
	c.step()
	if function == 0 {
		return c.control_read(offset)
	}
	if function == 1 {
		return c.alpha_read(offset)
	}
	c.fail('read of function ${function} at ${offset:x}')
	return ~u32(0)
}

fn write32(context voidptr, function int, offset u32, value u32) {
	mut c := unsafe { &Chip(context) }
	c.mmio_writes++
	if c.quiet {
		return
	}
	if !c.there(function, 'write') {
		return
	}
	if function == 0 {
		c.control_write(offset, value)
	} else if function == 1 {
		c.alpha_write(offset, value)
	} else {
		c.fail('write of function ${function} at ${offset:x}')
	}
	c.step()
}

fn allocate(context voidptr, function int, size u64) bus.Memory {
	mut c := unsafe { &Chip(context) }
	c.allocations++
	if c.stopped || function < 0 || function > 2 || size == 0 || size & 0x3fff != 0 {
		c.fail('memory of ${size} for function ${function}')
	}
	if c.allocations == c.refuse_memory {
		return bus.Memory{}
	}
	mut memory := unsafe { nil }
	if C.posix_memalign(&memory, 0x4000, uint(size)) != 0 {
		panic('no memory')
	}
	C.memset(memory, 0, uint(size))
	mut address := u64(0x2000000000) + u64(function) * 0x1000000000
	for region in c.regions {
		if region.function == function && region.address + region.size + 0x4000 > address {
			address = region.address + region.size + 0x4000
		}
	}
	if c.allocations == c.odd_memory {
		address += u64(1) << 40
	}
	c.regions << Region{ function: function, address: address, size: size, cpu: unsafe { &u8(memory) } }
	return bus.Memory{ cpu: memory, address: address, size: size }
}

fn master(context voidptr, function int, on bool) bool {
	mut c := unsafe { &Chip(context) }
	if !c.there(function, 'mastering') {
		return false
	}
	if on && c.master_refused[function] {
		return false
	}
	c.mastered[function] = on
	return on || !c.master_stuck[function]
}

fn cycle(context voidptr) int {
	mut c := unsafe { &Chip(context) }
	c.cycles++
	if c.functions != 1 || c.stage_control != 4 || c.mastered[0] {
		c.fail('the link is cycled at stage ${c.stage_control}, mastering ${c.mastered[0]}')
	}
	if c.cycle_result != 0 {
		return c.cycle_result
	}
	c.time += 150000
	c.stage_control = c.stage_after
	return 0
}

fn enumerate(context voidptr) int {
	mut c := unsafe { &Chip(context) }
	c.enumerated++
	if c.stage_control != 1 || c.functions != 1 {
		c.fail('the functions are looked for at stage ${c.stage_control}')
	}
	if c.enumerate_result != 0 {
		return c.enumerate_result
	}
	c.functions = 3
	return 0
}

// Memory as a function sees it.
pub fn (mut c Chip) dma(function int, address u64, size u64) &u8 {
	if !c.mastered[function] {
		c.fail('function ${function} uses memory, which it was not let')
	}
	for region in c.regions {
		if region.function == function && address >= region.address
			&& address + size <= region.address + region.size {
			return unsafe { region.cpu + (address - region.address) }
		}
	}
	c.fail('function ${function} is pointed at ${size} bytes at ${address:x}')
	return unsafe { nil }
}

pub fn (mut c Chip) bytes(function int, address u64, size u64) []u8 {
	p := c.dma(function, address, size)
	mut out := []u8{len: int(size)}
	if p != unsafe { nil } && size != 0 {
		unsafe { C.memcpy(out.data, p, uint(size)) }
	}
	return out
}

pub fn (mut c Chip) store(function int, address u64, bytes []u8) {
	p := c.dma(function, address, u64(bytes.len))
	if p != unsafe { nil } && bytes.len != 0 {
		unsafe { C.memcpy(p, bytes.data, uint(bytes.len)) }
	}
}

pub fn le(bytes []u8, at int, size int) u64 {
	mut value := u64(0)
	for i in 0 .. size {
		value |= u64(bytes[at + i]) << (8 * i)
	}
	return value
}

pub fn set(mut bytes []u8, at int, size int, value u64) {
	for i in 0 .. size {
		bytes[at + i] = u8(value >> (8 * i))
	}
}

// Everything the driver shares with the device, to see that it stays as it is.
pub fn (c &Chip) sum() u64 {
	mut h := u64(14695981039346656037)
	for region in c.regions {
		for i := u64(0); i + 8 <= region.size; i += 8 {
			h = (h ^ unsafe { *(&u64(region.cpu + i)) }) * 1099511628211
		}
	}
	return h
}

// Whether a run of bytes is anywhere in the shared memory.
pub fn (c &Chip) holds(bytes []u8) bool {
	for region in c.regions {
		if C.memmem(region.cpu, uint(region.size), bytes.data, uint(bytes.len)) != unsafe { nil } {
			return true
		}
	}
	return false
}
