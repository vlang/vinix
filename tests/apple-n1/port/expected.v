// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Every write of the references, in their order, spelled out from them: m1n1's stages S
// and B to F, Linux's adoption, DART and enumeration, and the cycle of centauri_pci.c
// around pcie-apple.c's reset_root_port. `checked` marks those m1n1 reads back, so that
// one which does not take must end it there.
module port

struct Want {
	place   Where
	index   int
	offset  u64
	width   int
	clear   u32
	set     u32
	exact   bool
	checked bool
}

fn exact(place Where, offset u64, value u32) Want {
	return Want{
		place:  place
		offset: offset
		width:  4
		set:    value
		exact:  true
	}
}

fn changed(place Where, offset u64, clear u32, set u32) Want {
	return Want{
		place:   place
		offset:  offset
		width:   4
		clear:   clear
		set:     set
		checked: true
	}
}

fn changed16(place Where, offset u64, clear u32, set u32) Want {
	return Want{
		place:  place
		offset: offset
		width:  2
		clear:  clear
		set:    set
	}
}

fn exact16(place Where, offset u64, value u32) Want {
	return Want{
		place:  place
		offset: offset
		width:  2
		set:    value
		exact:  true
	}
}

// Not read back by the references, but here, before anything depends on it.
fn insisted(want Want) Want {
	return Want{
		...want
		checked: true
	}
}

fn unchecked(want Want) Want {
	return Want{
		...want
		checked: false
	}
}

fn of_function(want Want, function int) Want {
	return Want{
		...want
		index: function
	}
}

fn tuned(place Where, tunes []Tune, is_checked bool) []Want {
	mut list := []Want{}
	for tune in tunes {
		want := changed(place, tune.offset, tune.mask, tune.value)
		list << if is_checked { want } else { unchecked(want) }
	}
	return list
}

fn want_shared() []Want {
	mut list := [changed(.aon, 0x5c, 0, 0x4)]
	list << tuned(.axi2af, tune_axi2af, true)
	list << exact(.rc, 0x04, 0)
	list << tuned(.phy, tune_phy, true)
	list << changed(.phy_ctl, 0x04, 0, 0x10)
	list << changed(.phy_ctl, 0x04, 0x20, 0)
	list << changed(.phy, 0x4000, 0, 0x1)
	list << changed(.phy_ctl, 0x00, 0, 0x08000000)
	list << exact(.rc, 0x54, 0x140)
	list << changed(.rc, 0x50, 0, 0x1)
	return list
}

fn want_reset(cycling bool) []Want {
	mut list := []Want{}
	list << exact(.port, 0x088, 0x110)
	list << exact(.port, 0x100, 0xffffffff)
	list << exact(.port, 0x148, 0xffffffff)
	list << exact(.port, 0x210, 0xffffffff)
	list << exact(.port, 0x080, 0)
	list << exact(.port, 0x084, 0)
	list << exact(.port, 0x104, 0xffffffff)
	list << exact(.port, 0x124, 0x100)
	list << exact(.port, 0x16c, 0)
	list << exact(.port, 0x13c, 0)
	list << exact(.port, 0x800, 0x100100)
	list << exact(.port, 0x808, 0x1001ff)
	list << exact(.port, 0x82c, 0x10000)
	if cycling {
		for i in 0 .. 64 {
			list << exact(.port, 0x3000 + u64(4 * i), 0)
		}
		for i in 0 .. 256 {
			list << exact(.port, 0x3800 + u64(4 * i), 0)
		}
	}
	list << exact(.port, 0x130, 0x03020000)
	list << exact(.port, 0x140, 0x10)
	list << exact(.port, 0x144, 0x253770)
	list << exact(.port, 0x21c, 0)
	list << exact(.port, 0x834, 0)
	list << exact(.port, 0x83c, 0)
	return list
}

// C and D.
fn want_enable() []Want {
	mut list := tuned(.port, tune_config, true)
	list << changed(.port, 0x800, 0, 0x1)
	list << changed(.port, 0x82c, 0, 0x1)
	list << changed(.port, 0x82c, 0x10000, 0)
	list << changed(.port, 0x800, 0, 0x100)
	list << changed(.root, 0x8bc, 0, 0x1)
	list << tuned(.root, tune_rc, true)
	list << changed(.root, 0x890, 0x03000000, 0)
	list << tuned(.root, tune_gen3, false)
	list << changed(.root, 0x890, 0x03000000, 0x01000000)
	list << tuned(.root, tune_gen4, false)
	list << changed(.root, 0x890, 0x03000000, 0)
	list << tuned(.root, tune_gen5, false)
	list << changed(.root, 0x194, 0, 0x1)
	list << Want{
		...changed16(.root, 0xa0, 0xf, 0x3)
		checked: true
	}
	list << changed(.root, 0x710, 0x3f0000, 0x10000)
	list << changed(.root, 0x80c, 0x1f00, 0x100)
	list << changed(.root, 0x7c, 0x3f0, 0x10)
	list << changed(.root, 0x8bc, 0x1, 0)
	list << changed16(.root, 0x80, 0, 0x400)
	list << changed(.root, 0x80c, 0, 0x20000)
	list << exact(.i2axi, 0x80, 1)
	return list
}

fn want_link() []Want {
	mut list := []Want{}
	list << changed(.lane, 0, 0, 0x1)
	list << changed(.lane, 0, 0, 0x2)
	list << changed(.lane, 0, 0x10, 0)
	list << changed(.lane, 0, 0, 0x200)
	list << changed(.lane, 0, 0, 0x400)
	list << changed(.perst, 0, 0x27f, 0x203)
	list << changed(.port, 0x080, 0, 0x1)
	return list
}

fn want_sizing(m &Model, function int) []Want {
	mut list := []Want{}
	mut bar := 0
	for bar < 6 {
		offset := 0x10 + u64(4 * bar)
		list << exact(.endpoint, offset, 0xffffffff)
		list << changed(.endpoint, offset, 0xffffffff, 0)
		there := bar == 0 || (function == 0 && bar == 4)
		if there && m.wide && !m.plain {
			list << exact(.endpoint, offset + 4, 0xffffffff)
			list << exact(.endpoint, offset + 4, 0)
			bar++
		}
		bar++
	}
	return list.map(of_function(unchecked(it), function))
}

// A function is told where its messages go: address, data, and how many.
fn want_messages(function int, count u32) []Want {
	address := u32(0xf0000000) + u32(function) * 0x4000
	list := [exact(.endpoint, 0x54, address), insisted(exact(.endpoint, 0x58, 0)),
		insisted(exact16(.endpoint, 0x5c, u32(0xa5a0) + u32(function) * 0x100)),
		insisted(changed16(.endpoint, 0x52, 0x70, count << 4 | 1))]
	return list.map(of_function(insisted(it), function))
}

// A stream that is let see the tables: its root, its control, a flush.
fn want_attach(function int, levels int) []Want {
	stream := u64(function) + 1
	return [insisted(exact(.dart, 0x1400 + 4 * stream, u32(mw_tables >> 12) | 1)),
		insisted(exact(.dart, 0x1000 + 4 * stream, if levels == 4 { 9 } else { 1 })),
		exact(.dart, 0x80, 0x8100 | u32(stream))]
}

fn want_dart_reset() []Want {
	mut list := []Want{}
	for i in 0 .. 19 {
		list << exact(.dart, 0x1000 + u64(4 * i), 0)
	}
	for i in 0 .. 19 {
		list << exact(.dart, 0x1400 + u64(4 * i), 0)
	}
	list << exact(.dart, 0xc00, 0xffffffff)
	list << exact(.dart, 0x4000, 4)
	list << exact(.dart, 0x80, 0x400)
	list << exact(.dart, 0x104, 0)
	for i in 0 .. 19 {
		list << exact(.dart, 0x80, 0x8100 | u32(i))
	}
	return list
}

fn want_windows() []Want {
	mut list := []Want{}
	list << insisted(exact(.root, 0x20, 0x89f08600))
	list << exact(.root, 0x2c, 0)
	list << insisted(exact(.root, 0x24, 0x85f08200))
	list << exact(.root, 0x28, 0)
	list << changed16(.root, 0x3e, 0, 0)
	list << Want{
		...changed16(.root, 0x04, 0, 0x406)
		checked: true
	}
	return list
}

fn want_cold(m &Model) []Want {
	mut list := want_shared()
	list << want_reset(false)
	list << want_enable()
	list << want_link()
	list << changed(.root, 0x18, 0xffffff, 0x010100)
	list << Want{
		...exact(.port, 0x3004, 0x80010100)
		checked: true
	}
	list << want_dart_reset()
	list << want_windows()
	list << want_sizing(m, 0)
	list << insisted(exact(.endpoint, 0x20, 0x82000000))
	list << exact(.endpoint, 0x24, 0)
	list << insisted(exact(.endpoint, 0x10, 0x84000000))
	list << exact(.endpoint, 0x14, 0)
	list << want_attach(0, 4)
	list << Want{
		...changed16(.endpoint, 0x04, 0x4, 0x402)
		checked: true
	}
	list << want_messages(0, 0)
	return list
}

fn want_enumeration(m &Model) []Want {
	mut list := []Want{}
	for function in 1 .. 3 {
		list << exact(.port, 0x3004 + u64(4 * function), u32(0x80010100) + u32(function) * 0x10001)
		list << want_sizing(m, function)
		list << of_function(exact(.endpoint, 0x10, 0x84000000 + u32(function) * 0x10000), function)
		list << of_function(exact(.endpoint, 0x14, 0), function)
		list << want_attach(function, 4)
		list << of_function(changed16(.endpoint, 0x04, 0x4, 0x402), function)
	}
	for function in [2, 1, 0] {
		list << want_messages(function, 5)
	}
	return list
}

fn want_disable() []Want {
	mut list := []Want{}
	list << changed(.port, 0x13c, 0, 0x100)
	list << changed(.port, 0x82c, 0, 0x1000000)
	list << changed(.port, 0x82c, 0, 0x10000)
	list << changed(.port, 0x82c, 0x1, 0)
	list << changed(.port, 0x82c, 0x1000000, 0)
	list << changed(.port, 0x13c, 0x100, 0)
	list << changed(.lane, 0, 0x80000000, 0)
	list << changed(.lane, 0, 0x400, 0)
	list << changed(.lane, 0, 0x200, 0)
	list << changed(.lane, 0, 0, 0x10)
	list << changed(.lane, 0, 0x1, 0)
	list << changed(.lane, 0, 0x2, 0)
	list << exact(.port, 0x100, 0xffffffff)
	list << changed(.port, 0x800, 0x1, 0)
	return list
}

// What takes the link down for good, which a restart asks for as well.
fn want_down() []Want {
	mut list := [exact16(.root, 0x04, 0)]
	list << changed(.root, 0x18, 0xffff00, 0)
	list << changed(.port, 0x800, 0, 0x100)
	list << exact(.port, 0x088, 0x11)
	list << changed(.perst, 0, 0x27f, 0x202)
	list << changed(.lane, 0, 0x80000000, 0)
	list << want_disable()
	return list
}

fn want_cycle() []Want {
	mut list := []Want{}
	list << changed16(.endpoint, 0x04, 0x4, 0)
	list << changed16(.endpoint, 0x44, 0x3, 0x103)
	list << want_down()
	list << want_reset(true)
	list << want_enable()
	list << exact(.port, 0x3004, 0x80010100)
	list << exact(.i2axi, 0x80, 1)
	list << want_link()
	list << exact(.port, 0x100, 0xffffffff)
	// pci_restore_state() of the root port: controls, then the header from its end.
	list << exact16(.root, 0x78, 0x0810)
	list << exact16(.root, 0x80, 0x0400)
	list << exact16(.root, 0x8c, 0)
	list << exact16(.root, 0x98, 0)
	list << exact16(.root, 0xa0, 0x3)
	list << exact(.root, 0x2c, 0)
	list << exact(.root, 0x28, 0)
	list << exact(.root, 0x24, 0x85f18201)
	list << exact(.root, 0x20, 0x89f08600)
	list << exact(.root, 0x18, 0x00010100)
	list << exact16(.root, 0x04, 0x406)
	// And of the endpoint.
	list << exact16(.endpoint, 0x78, 0x2810)
	list << exact16(.endpoint, 0x80, 0)
	list << exact16(.endpoint, 0x98, 0)
	list << exact16(.endpoint, 0xa0, 0x3)
	list << exact(.endpoint, 0x20, 0x8200000c)
	list << exact(.endpoint, 0x10, 0x8400000c)
	list << exact16(.endpoint, 0x04, 0x406)
	// pci_restore_msi_state(): off, where to, on. Again once it is awake.
	list << changed16(.endpoint, 0x52, 0x1, 0)
	list << want_messages(0, 0)
	list << exact16(.endpoint, 0x44, 0x0008)
	list << exact16(.endpoint, 0x04, 0x406)
	list << changed16(.endpoint, 0x52, 0x1, 0)
	list << want_messages(0, 0)
	return list
}

// The first difference of what was written from what should have been, or ''.
fn differs(got []Access, want []Want) string {
	for i in 0 .. if got.len > want.len { got.len } else { want.len } {
		if i >= got.len {
			w := want[i]
			return 'write ${i} is missing: ${w.place} ${w.offset:x} of ${want.len}'
		}
		g := got[i]
		if i >= want.len {
			return 'write ${i} is too many: ${g.place}${g.index} ${g.offset:x} <- ${g.value:x}'
		}
		w := want[i]
		value := if w.exact { w.set } else { (g.old & ~w.clear) | w.set }
		if g.place != w.place || g.index != w.index || g.offset != w.offset || g.width != w.width
			|| g.value != value {
			return 'write ${i}: ${g.place}${g.index} ${g.offset:x} ${g.old:x} <- ${g.value:x} (${g.width}), not ${w.place}${w.index} ${w.offset:x} <- ${value:x} (${w.width})'
		}
	}
	return ''
}
