// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Power domains by name, from the table of iBoot's pmgr node: m1n1 src/pmgr.c (MIT and
// GPL-2.0-only), for the kind the T6050 has, with 16-bit IDs and groups of registers.
//
// Vinix's own pmgr driver goes by addresses, and turns automatic power management on
// again once a domain is up. The port wants it off.
module port

const pmgr_record = u32(48)
const pmgr_virtual = u8(0x10)
const pmgr_parents = 2
const pmgr_depth = 16
pub const pmgr_groups = 16

const ps_target = u32(0x0f)
const ps_actual = u32(0xf0)
const ps_was_gated = u32(0x300)
const ps_auto = u32(1) << 28

pub struct Pmgr {
pub mut:
	context voidptr
	// The register at a CPU address, and what to wait with.
	read32   fn (voidptr, u64) u32  = unsafe { nil }
	write32  fn (voidptr, u64, u32) = unsafe { nil }
	delay_us fn (voidptr, u32)      = unsafe { nil }
	devices  &u8                    = unsafe { nil }
	length   u32
	// Where the registers of each group start.
	groups      [16]u64
	group_count u32
}

fn le16(data &u8) u32 {
	return unsafe { u32(data[0]) | u32(data[1]) << 8 }
}

// The table is of the kind that is known here.
pub fn (m &Pmgr) valid() bool {
	if m.devices == unsafe { nil } || m.length < 2 * pmgr_record || m.length % pmgr_record != 0
		|| m.group_count == 0 || m.group_count > pmgr_groups {
		return false
	}
	// Where 8-bit IDs are used the first two differ (m1n1, pmgr_init).
	return unsafe { m.devices[3] == m.devices[pmgr_record + 3] }
}

@[inline]
fn (m &Pmgr) record(index int) &u8 {
	return unsafe { m.devices + u32(index) * pmgr_record }
}

@[inline]
fn (m &Pmgr) count() int {
	return int(m.length / pmgr_record)
}

@[inline]
fn (m &Pmgr) is_virtual(index int) bool {
	return unsafe { m.record(index)[0] } & pmgr_virtual != 0
}

@[inline]
fn (m &Pmgr) id(index int) u32 {
	return le16(unsafe { m.record(index) + 26 })
}

@[inline]
fn (m &Pmgr) parent(index int, which int) u32 {
	return le16(unsafe { m.record(index) + 4 + 2 * which })
}

fn (m &Pmgr) by_id(id u32) int {
	for i in 0 .. m.count() {
		if m.id(i) == id {
			return i
		}
	}
	return -1
}

// The real domain of a name. A virtual one, which has no register, may share it.
pub fn (m &Pmgr) find(name string) int {
	for i in 0 .. m.count() {
		if m.is_virtual(i) {
			continue
		}
		text := unsafe { m.record(i) + 32 }
		mut length := 0
		for length < 16 && unsafe { text[length] } != 0 {
			length++
		}
		if length == name.len && unsafe { tos(text, length) } == name {
			return i
		}
	}
	return -1
}

// The register of a domain, as the CPU addresses it, or 0.
pub fn (m &Pmgr) register(index int) u64 {
	if index < 0 || m.is_virtual(index) {
		return 0
	}
	word := le32(unsafe { m.record(index) + 16 })
	group := word >> 24
	if group >= m.group_count || m.groups[group] == 0 {
		return 0
	}
	return m.groups[group] + (word & 0xffffff)
}

fn (m &Pmgr) state(index int) u32 {
	return m.read32(m.context, m.register(index))
}

fn (m &Pmgr) requested(index int) bool {
	value := m.state(index)
	return value & ps_auto != 0 || value & ps_target == ps_target
}

fn (m &Pmgr) activate(index int) bool {
	address := m.register(index)
	if address == 0 {
		return false
	}
	old := m.read32(m.context, address)
	m.write32(m.context, address, (old & ~(ps_auto | ps_was_gated | ps_target)) | ps_target)
	for _ in 0 .. 10000 {
		if m.read32(m.context, address) & ps_actual == ps_actual {
			return true
		}
		m.delay_us(m.context, 1)
	}
	return false
}

// Whether a domain is on: 1, 0, or -1 for none of that name.
pub fn (m &Pmgr) is_on(name string) int {
	index := m.find(name)
	if m.register(index) == 0 {
		return -1
	}
	return if m.state(index) & ps_actual == ps_actual { 1 } else { 0 }
}

// Turn a domain on, and leave automatic power management off.
pub fn (m &Pmgr) raise(name string) bool {
	index := m.find(name)
	return m.register(index) != 0 && m.activate(index) && m.state(index) & ps_auto == 0
}

// m1n1 turns on what domains that are on depend on, for all of them and before anything
// else; a machine that has not been through it may have this one off under one that is
// on. Here that is done for one domain and what is above it, if something below needs it.
pub fn (m &Pmgr) settle(name string) bool {
	index := m.find(name)
	if m.register(index) == 0 {
		return false
	}
	if m.requested(index) || !m.needed(index, 0) {
		return true
	}
	return m.raise_parents(index, 0) && m.activate(index)
}

fn (m &Pmgr) needed(index int, depth int) bool {
	if depth > pmgr_depth {
		return false
	}
	id := m.id(index)
	for i in 0 .. m.count() {
		if m.is_virtual(i) || m.register(i) == 0 || (m.parent(i, 0) != id && m.parent(i, 1) != id) {
			continue
		}
		if m.requested(i) || m.needed(i, depth + 1) {
			return true
		}
	}
	return false
}

fn (m &Pmgr) raise_parents(index int, depth int) bool {
	if depth > pmgr_depth {
		return false
	}
	for which in 0 .. pmgr_parents {
		id := m.parent(index, which)
		if id == 0 {
			continue
		}
		above := m.by_id(id)
		if above < 0 || m.is_virtual(above) || m.register(above) == 0 || m.requested(above) {
			continue
		}
		if !m.raise_parents(above, depth + 1) || !m.activate(above) {
			return false
		}
	}
	return true
}
