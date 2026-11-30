// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Domains by name, out of a table as iBoot's, against a model of the registers.
module port

struct Domains {
mut:
	regs   map[u64]u32
	writes [][]u64
	// Never comes on.
	stuck u64
	clock u64
	wrong []string
	on    map[u64]u64
}

fn domains_read(context voidptr, address u64) u32 {
	mut d := unsafe { &Domains(context) }
	if address !in d.regs {
		d.wrong << 'a read of ${address:x}'
		return 0
	}
	value := d.regs[address]
	if address in d.on && d.clock >= d.on[address] && address != d.stuck {
		d.regs[address] = value | 0xf0
	}
	return d.regs[address]
}

fn domains_write(context voidptr, address u64, value u32) {
	mut d := unsafe { &Domains(context) }
	if address !in d.regs {
		d.wrong << 'a write of ${address:x}'
		return
	}
	d.writes << [address, u64(value)]
	d.regs[address] = value & ~u32(0x300)
	if value & 0xf == 0xf {
		d.on[address] = d.clock + 20
	}
}

fn domains_delay(context voidptr, us u32) {
	mut d := unsafe { &Domains(context) }
	d.clock += us
}

fn domain_record(flags u8, id u16, parents []u16, group u8, offset u32, name string) []u8 {
	mut r := []u8{len: 48}
	r[0] = flags
	for i, parent in parents {
		r[4 + 2 * i] = u8(parent)
		r[5 + 2 * i] = u8(parent >> 8)
	}
	r[16] = u8(offset)
	r[17] = u8(offset >> 8)
	r[18] = u8(offset >> 16)
	r[19] = group
	r[26] = u8(id)
	r[27] = u8(id >> 8)
	for i in 0 .. name.len {
		r[32 + i] = name[i]
	}
	return r
}

const group_a = u64(0x280600000)
const group_b = u64(0x280900000)

// The M5's, in short: what the port hangs on, and a virtual domain of the name of a
// real one, before it.
fn new_domains() (&Domains, &Pmgr) {
	mut d := &Domains{}
	mut table := []u8{}
	table << domain_record(0, 64, [u16(0), 0], 0, 0x250, 'GPIO')
	table << domain_record(0x10, 572, [u16(156), 0], 0, 0, 'APCIE_PHY_SW')
	table << domain_record(0, 137, [u16(0), 0], 1, 0x118, 'APCIE_GP')
	table << domain_record(0x10, 138, [u16(0), 0], 1, 0x120, 'APCIE_GE')
	table << domain_record(8, 49, [u16(0), 0], 0, 0x200, 'FAB0')
	table << domain_record(8, 141, [u16(49), 0], 1, 0x138, 'FAB6_SOC')
	table << domain_record(0, 143, [u16(137), 141], 1, 0x148, 'APCIE_SYS_GP')
	table << domain_record(0x10, 151, [u16(138), 141], 1, 0x188, 'APCIE_SYS_GE')
	table << domain_record(0, 156, [u16(143), 151], 1, 0x1b0, 'APCIE_PHY_SW')
	table << domain_record(0, 174, [u16(156), 0], 1, 0x240, 'APHY_ST0_AUS5_A')
	table << domain_record(0, 177, [u16(156), 0], 1, 0x258, 'APHY_GP_AUS5_A')
	table << domain_record(0, 200, [u16(137), 0], 1, 0x300, 'SIXTEEN_LETTERS_')
	copy := unsafe { &u8(malloc(table.len)) }
	unsafe { vmemcpy(copy, table.data, table.len) }
	for offset in [0x250, 0x200] {
		d.regs[group_a + u64(offset)] = 0xff
	}
	for offset in [0x118, 0x138, 0x148, 0x1b0, 0x240, 0x258, 0x300] {
		d.regs[group_b + u64(offset)] = 0xff
	}
	mut p := &Pmgr{
		context:     voidptr(d)
		read32:      domains_read
		write32:     domains_write
		delay_us:    domains_delay
		devices:     copy
		length:      u32(table.len)
		group_count: 2
	}
	p.groups[0] = group_a
	p.groups[1] = group_b
	return d, p
}

fn test_domains_are_found_by_name() {
	d, p := new_domains()
	assert p.valid()
	assert p.register(p.find('GPIO')) == group_a + 0x250
	// Not the virtual one of the same name.
	assert p.register(p.find('APCIE_PHY_SW')) == group_b + 0x1b0
	assert p.register(p.find('SIXTEEN_LETTERS_')) == group_b + 0x300
	for name in ['APCIE_GE', 'APCIE', 'APCIE_GPX', 'SIXTEEN_LETTERS', 'SIXTEEN_LETTERS_X', ''] {
		assert p.find(name) == -1, name
		assert p.register(p.find(name)) == 0
		assert p.is_on(name) == -1
		assert !p.raise(name) && !p.settle(name)
	}
	assert d.writes.len == 0 && d.wrong.len == 0
}

fn test_tables_of_another_kind() {
	_, mut p := new_domains()
	unsafe {
		// IDs of 8 bits.
		p.devices[3] = 1
	}
	assert !p.valid()
	unsafe {
		p.devices[3] = 0
	}
	assert p.valid()
	p.length--
	assert !p.valid()
	p.length = 48
	assert !p.valid()
	p.length = 0
	assert !p.valid()
	_, mut q := new_domains()
	q.group_count = 0
	assert !q.valid()
	q.group_count = 17
	assert !q.valid()
	q.group_count = 1
	assert q.valid() && q.register(q.find('APCIE_GP')) == 0
	q.group_count = 2
	q.groups[1] = 0
	assert q.register(q.find('APCIE_GP')) == 0
}

fn test_is_on_is_what_it_is_and_not_what_is_wanted() {
	mut d, p := new_domains()
	assert p.is_on('APCIE_GP') == 1
	for value in [u32(0x0f), 0x4f, 0, 0x1000000f, 0x7f] {
		d.regs[group_b + 0x118] = value
		assert p.is_on('APCIE_GP') == 0
	}
	assert d.writes.len == 0
}

fn test_raise() {
	mut d, p := new_domains()
	address := group_b + 0x148
	d.regs[address] = 0x1f000300
	assert p.raise('APCIE_SYS_GP')
	// Automatic power management off, the flags cleared, the rest as it was.
	assert d.writes == [[address, u64(0x0f00000f)]]
	assert d.regs[address] & 0x100000ff == 0xff
	d.regs[address] = 0
	d.on.delete(address)
	d.stuck = address
	start := d.clock
	assert !p.raise('APCIE_SYS_GP')
	assert d.clock - start >= 9_000 && d.clock - start < 20_000
	assert d.wrong.len == 0
}

fn test_settle_raises_what_is_needed_below_and_its_parents_first() {
	mut d, p := new_domains()
	for offset in [0x118, 0x138, 0x148, 0x258] {
		d.regs[group_b + u64(offset)] = 0
	}
	// PHY_SW is on, and SYS_GP, GP and FAB6 under it are not.
	assert p.settle('APCIE_GP')
	assert d.writes == [[group_b + 0x118, u64(0x0f)]]
	assert p.settle('FAB6_SOC')
	assert d.writes.len == 2 && d.writes[1] == [group_b + 0x138, u64(0x0f)]
	// What is off and needed by nobody stays off.
	assert p.settle('APHY_GP_AUS5_A')
	assert d.writes.len == 2
	// What is on, or means to be, is left alone.
	assert p.settle('GPIO')
	d.regs[group_b + 0x118] = 0x10000000
	assert p.settle('APCIE_GP')
	assert d.writes.len == 2 && d.wrong.len == 0
}

fn test_settle_goes_up_from_the_domain() {
	mut d, p := new_domains()
	for offset in [0x118, 0x138, 0x148] {
		d.regs[group_b + u64(offset)] = 0
	}
	d.regs[group_a + 0x200] = 0
	assert p.settle('APCIE_SYS_GP')
	assert d.writes.map(it[0]) == [group_b + 0x118, group_a + 0x200, group_b + 0x138, group_b + 0x148]
	assert d.wrong.len == 0
	// A parent that does not come on ends it before the child.
	mut e, q := new_domains()
	e.regs[group_b + 0x118] = 0
	e.regs[group_b + 0x148] = 0
	e.stuck = group_b + 0x118
	assert !q.settle('APCIE_SYS_GP')
	assert e.writes.map(it[0]) == [group_b + 0x118]
}

fn test_settle_leaves_what_nobody_needs() {
	mut d, p := new_domains()
	for offset in [0x118, 0x148, 0x1b0, 0x240, 0x258, 0x300] {
		d.regs[group_b + u64(offset)] = 0
	}
	for name in ['APCIE_GP', 'APCIE_SYS_GP', 'APCIE_PHY_SW'] {
		assert p.settle(name)
	}
	assert d.writes.len == 0
	// One that would be gated by itself needs it.
	d.regs[group_b + 0x240] = 0x1000000f
	assert p.settle('APCIE_GP')
	assert d.writes.map(it[0]) == [group_b + 0x118]
}
