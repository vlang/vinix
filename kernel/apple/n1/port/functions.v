// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// What is behind the port once it has a link: the bridge, the three functions of the N1,
// their BARs, the routes that say which DART stream a function's accesses are, and
// whether they may make any. The order is Linux's: a function is routed, then
// translated, then answers, then knows where its messages go (messages.v), and last of
// all reaches memory. Legacy interrupts are off by the command register.
module port

const pci_memory = u16(0x0002)
const pci_master = u16(0x0004)
const pci_intx_off = u16(0x0400)

// Inside the 32-bit window, where macOS puts the N1 as well: its prefetchable BARs from
// 32 MiB on, the others, of which it has none, from 96 MiB. The bridge is told once.
const prefetch_offset = u64(0x02000000)
const prefetch_size = u64(0x04000000)
const memory_offset = prefetch_offset + prefetch_size
const memory_size = u64(0x04000000)
const windows_end = memory_offset + memory_size

@[inline]
fn (p &Port) config(function int) u64 {
	return p.board.ecam + (u64(p.bus) << 20) + (u64(function) << 12)
}

fn (p &Port) route_of(function int) u32 {
	return rid2sid_valid | (stream_of(function) << 16) | (p.bus << 8) | u32(function)
}

// Write, and require it back under a mask.
fn (mut p Port) put(what string, address u64, value u32, mask u32) bool {
	p.write32(address, value)
	return p.expect(what, address, mask, value)
}

// The entry of a stream is the one of its number.
fn (mut p Port) route(function int) bool {
	address := p.ctl() + port_rid2sid + 4 * u64(stream_of(function))
	value := p.read32(address)
	if value & rid2sid_valid != 0 {
		return p.fail('a route is there already', address, value)
	}
	if !p.put('a route', address, p.route_of(function), 0xffffffff) {
		return false
	}
	p.function[function].routed = true
	return true
}

fn window(first u64, size u64) u32 {
	last := first + size - 1
	return u32((first >> 16) & 0xfff0) | u32(last & 0xfff00000)
}

// What the bridge passes down, and that it passes accesses to memory up.
fn (mut p Port) open_bridge() bool {
	p.stage = .windows
	root := p.root()
	memory := window(p.board.window_bus + memory_offset, memory_size)
	prefetch := window(p.board.window_bus + prefetch_offset, prefetch_size)
	if !(p.put('memory window', root + 0x20, memory, 0xfff0fff0)
		&& p.put('prefetchable limit', root + 0x2c, 0, 0xffffffff)
		&& p.put('prefetchable window', root + 0x24, prefetch, 0xfff0fff0)
		&& p.put('prefetchable base', root + 0x28, 0, 0xffffffff)) {
		return false
	}
	p.write16(root + 0x3e, p.read16(root + 0x3e))
	// Nothing on this link idles (ASPM): the N1's ROM takes the SoC down with it when
	// the link first does.
	if !p.no_aspm(root, p.root_pcie) || !p.no_aspm(p.config(0), p.function[0].pcie) {
		return false
	}
	p.bridged = true
	command := p.read16(root + 4) | pci_memory | pci_master | pci_intx_off
	p.write16(root + 4, command)
	got := p.read16(root + 4)
	if got & (pci_memory | pci_master) != pci_memory | pci_master {
		return p.fail('the command of the root port', root + 4, got)
	}
	p.memory_next = p.board.window_bus + memory_offset
	p.prefetch_next = p.board.window_bus + prefetch_offset
	return true
}

// Link control without L0s, L1 and CLKREQ#.
fn (mut p Port) no_aspm(config u64, capability u32) bool {
	address := config + capability + 0x10
	control := p.read16(address)
	if control & 0x103 == 0 {
		return true
	}
	p.write16(address, control & ~u16(0x103))
	got := p.read16(address)
	if got & 0x103 != 0 {
		return p.fail('the link is allowed to idle', address, got)
	}
	return true
}

// How big a function's BARs are. It must not answer them meanwhile.
fn (mut p Port) size_bars(function int) bool {
	config := p.config(function)
	mut index := 0
	for index < 6 {
		address := config + 0x10 + u64(4 * index)
		old := p.read32(address)
		p.write32(address, 0xffffffff)
		mask := p.read32(address)
		p.write32(address, old)
		mut bar := Bar{}
		// Absent, or I/O, which nobody decodes here.
		if mask == 0 || mask == 0xffffffff || mask & 1 != 0 {
			p.function[function].bars[index] = bar
			index++
			continue
		}
		bar.wide = (mask >> 1) & 3 == 2
		bar.prefetchable = mask & 8 != 0
		mut low := u64(mask & 0xfffffff0)
		if bar.wide {
			if index == 5 {
				return p.fail('a BAR of 64 bits has no second half', address, mask)
			}
			second := p.read32(address + 4)
			p.write32(address + 4, 0xffffffff)
			low |= u64(p.read32(address + 4)) << 32
			p.write32(address + 4, second)
		} else {
			low |= u64(0xffffffff) << 32
		}
		bar.size = ~low + 1
		if bar.size < 16 || bar.size & (bar.size - 1) != 0 || bar.size > prefetch_size {
			return p.fail('the size of a BAR', address, mask)
		}
		p.function[function].bars[index] = bar
		index += if bar.wide { 2 } else { 1 }
	}
	return true
}

// The biggest first, so that nothing is lost to alignment.
fn (mut p Port) place_bars(function int) bool {
	config := p.config(function)
	for {
		mut pick := -1
		for i in 0 .. 6 {
			bar := unsafe { &p.function[function].bars[i] }
			if bar.size != 0 && bar.bus == 0
				&& (pick < 0 || bar.size > p.function[function].bars[pick].size) {
				pick = i
			}
		}
		if pick < 0 {
			return true
		}
		mut bar := unsafe { &p.function[function].bars[pick] }
		address := config + 0x10 + u64(4 * pick)
		start := if bar.prefetchable { prefetch_offset } else { memory_offset }
		room := if bar.prefetchable { prefetch_size } else { memory_size }
		next := if bar.prefetchable { p.prefetch_next } else { p.memory_next }
		first := (next + bar.size - 1) & ~(bar.size - 1)
		if first + bar.size > p.board.window_bus + start + room {
			return p.fail('no room for a BAR', address, u32(bar.size))
		}
		if !p.put('a BAR', address, u32(first), 0xfffffff0)
			|| (bar.wide && !p.put('the second half of a BAR', address + 4, 0, 0xffffffff)) {
			return false
		}
		bar.bus = first
		if bar.prefetchable {
			p.prefetch_next = first + bar.size
		} else {
			p.memory_next = first + bar.size
		}
	}
	return false
}

// BARs, the way to memory, and the answering to reads.
fn (mut p Port) set_up_function(function int, minimum u64) bool {
	p.stage = .resources
	config := p.config(function)
	if !p.size_bars(function) || !p.place_bars(function) {
		return false
	}
	bar := unsafe { &p.function[function].bars[0] }
	if bar.size < minimum {
		return p.fail('BAR 0 is too small', config + 0x10, u32(bar.size))
	}
	registers := p.hw.map_registers(p.hw.context, p.board.window_cpu + (bar.bus - p.board.window_bus),
		bar.size)
	if registers == 0 {
		return p.fail('BAR 0 cannot be mapped', config + 0x10, u32(bar.bus))
	}
	if !p.dart_attach(function) {
		return false
	}
	p.stage = .resources
	command := (p.read16(config + 4) & ~pci_master) | pci_memory | pci_intx_off
	p.write16(config + 4, command)
	got := p.read16(config + 4)
	if got & (pci_memory | pci_master | pci_intx_off) != pci_memory | pci_intx_off {
		return p.fail('the command of a function', config + 4, got)
	}
	p.function[function].registers = registers
	p.function[function].decoding = true
	return true
}

// The first function, after the handover checks.
fn (mut p Port) set_up() bool {
	p.stage = .adoption
	if !p.route(0) || !p.dart_reset() || !p.map_messages() || !p.open_bridge() {
		return false
	}
	return p.set_up_function(0, 0x9080) && p.set_messages(0, 0)
}

// Alpha and Beta, which are there once the firmware runs.
pub fn (mut p Port) enumerate() bool {
	if !p.ready || p.enumerated || !p.link_settled() {
		return false
	}
	p.stop = Stop{}
	p.strict = true
	if !p.set_up_others() {
		p.close_dma()
		return false
	}
	p.enumerated = true
	p.stage = .done
	return true
}

fn (mut p Port) set_up_others() bool {
	for function in 1 .. functions {
		p.stage = .enumeration
		config := p.config(function)
		identity := p.read32(config)
		if identity != n1_control + (u32(function) << 16) {
			return p.fail('a function of the N1 is missing', config, identity)
		}
		command := p.read16(config + 4)
		if command & 7 != 0 {
			return p.fail('a function decodes or masters already', config + 4, command)
		}
		if !p.endpoint_plain(function) || !p.no_aspm(config, p.function[function].pcie)
			|| !p.route(function) || !p.set_up_function(function, 0x2000) {
			return false
		}
		p.function[function].identity = identity
	}
	for function := functions - 1; function >= 0; function-- {
		if !p.set_messages(function, messages_32) {
			return false
		}
	}
	return true
}

// Whether a function may reach memory. Taken away, it is so only when what it had
// outstanding has ended (Linux's pci_wait_for_pending_transaction, and its patience).
pub fn (mut p Port) master(function int, on bool) bool {
	if function < 0 || function >= functions || !p.ready || !p.link_settled() {
		return false
	}
	f := unsafe { &p.function[function] }
	if !f.decoding || (on && (!f.routed || !f.attached || !f.signals)) {
		return false
	}
	return if on { p.start_dma(function) } else { p.stop_dma(function) }
}

fn (mut p Port) start_dma(function int) bool {
	address := p.config(function) + 4
	p.write16(address, p.read16(address) | pci_master)
	return p.read16(address) & (pci_master | pci_memory) == pci_master | pci_memory
}

fn (mut p Port) stop_dma(function int) bool {
	address := p.config(function) + 4
	command := p.read16(address)
	if command == 0xffff {
		return false
	}
	p.write16(address, command & ~pci_master)
	if p.read16(address) & pci_master != 0 {
		return false
	}
	status := p.config(function) + p.function[function].pcie + 0x0a
	for attempt in 0 .. 4 {
		if attempt != 0 {
			p.sleep_ms(u32(100) << (attempt - 1))
		}
		if p.read16(status) & 0x20 == 0 {
			return true
		}
	}
	return false
}

// After a failure: nothing behind the port reaches memory any more. The bridge answers
// whatever the link does, the functions only with one and while their bus has its number.
fn (mut p Port) close_dma() {
	p.ready = false
	if !p.bridged {
		return
	}
	p.write16(p.root() + 4, 0)
	if !p.behind_answers() {
		return
	}
	for function in 0 .. functions {
		address := p.config(function) + 4
		if p.function[function].decoding && p.read16(address) != 0xffff {
			p.silence(function)
			p.write16(address, p.read16(address) & ~pci_master)
		}
	}
}

// The link is there and the bus behind it has its number.
fn (p &Port) behind_answers() bool {
	return p.link_settled() && (p.read32(p.root() + 0x18) >> 8) & 0xff == p.bus
}

// For diagnostics: how the port is, once it has been got as far as its root port. What
// a register without power or clock answers with is an SError.
pub struct Condition {
pub:
	known  bool
	link   u32
	status u32
	reset  u32
	lane   u32
	perst  u32
	// The state of the training, in the low six bits.
	ltssm u32
}

pub fn (p &Port) condition() Condition {
	if p.root_pcie == 0 {
		return Condition{}
	}
	return Condition{
		known:  true
		link:   p.read32(p.ctl() + port_linksts)
		status: p.read32(p.ctl() + port_status)
		reset:  p.read32(p.ctl() + port_reset)
		lane:   p.read32(p.board.lane)
		perst:  p.read32(p.board.perst)
		ltssm:  p.read32(p.root() + dbi_debug0)
	}
}

// Configuration space of a function, or all ones when nothing would answer.
pub fn (p &Port) config_read32(function int, offset u32) u32 {
	if !p.reachable(function) || offset & 3 != 0 || offset >= 0x1000 || !p.link_settled() {
		return 0xffffffff
	}
	return p.read32(p.config(function) + offset)
}

pub fn (p &Port) config_write32(function int, offset u32, value u32) {
	if !p.reachable(function) || offset & 3 != 0 || offset >= 0x1000 || !p.link_settled() {
		return
	}
	p.write32(p.config(function) + offset, value)
}

// The registers behind BAR 0.
pub fn (p &Port) register_read32(function int, offset u32) u32 {
	if !p.reachable(function) || offset & 3 != 0
		|| u64(offset) + 4 > p.function[function].bars[0].size {
		return 0xffffffff
	}
	return p.read32(p.function[function].registers + offset)
}

pub fn (p &Port) register_write32(function int, offset u32, value u32) {
	if !p.reachable(function) || offset & 3 != 0
		|| u64(offset) + 4 > p.function[function].bars[0].size {
		return
	}
	p.write32(p.function[function].registers + offset, value)
}

@[inline]
fn (p &Port) reachable(function int) bool {
	return p.ready && function >= 0 && function < functions && p.function[function].decoding
}
