// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// From a port without power to a link with the N1's ROM at the other end: the stages A,
// S and B to G of m1n1 src/pcie_t6050.c (MIT), for port 0 alone, with its predicates.
// Linux's port_enable, port_configure and port_link (pcie-apple.c, GPL-2.0) are the same
// registers in the same order, so the training after the N1's ROM stage shares C, D and
// E with the first one; what differs is said at each.
module port

const port_ltssm = u64(0x080)
const port_intstat = u64(0x100)
const port_msicfg = u64(0x124)
const port_clkrst = u64(0x0a8)
const port_linksts = u64(0x208)
const port_appclk = u64(0x800)
const port_status = u64(0x804)
const port_reset = u64(0x82c)
const port_rid2sid = u64(0x3000)
const port_msimap = u64(0x3800)
const rid2sid_entries = 64
const msimap_entries = 256
const rid2sid_valid = u32(1) << 31

const linksts_up = u32(1) << 0
const linksts_busy = u32(1) << 2

const dbi_gen3_eq = u64(0x194)
const dbi_link_width = u64(0x710)
const dbi_debug0 = u64(0x728)
const dbi_gen2_ctrl = u64(0x80c)
const dbi_shadow_sel = u64(0x890)
const dbi_ro_wr_en = u64(0x8bc)

const gpio_perst_mask = u32(0x27f)
const gpio_perst_low = u32(0x202)
const gpio_perst_lock = u32(1) << 21

// The reset table (B). Port interrupts stay masked, INTx too (Linux leaves INTx open).
const reset_offsets = [u32(0x088), 0x100, 0x148, 0x210, 0x080, 0x084, 0x104, 0x124, 0x16c, 0x13c,
	0x800, 0x808, 0x82c, 0x130, 0x140, 0x144, 0x21c, 0x834, 0x83c]!
const reset_values = [u32(0x110), 0xffffffff, 0xffffffff, 0xffffffff, 0, 0, 0xffffffff, 0x100,
	0, 0, 0x100100, 0x1001ff, 0x10000, 0x03020000, 0x10, 0x253770, 0, 0, 0]!
// Linux clears the tables of routes and MSIs where the first 13 of these end.
const reset_early = 13

const apple_root_port = u32(0x100c106b)
const n1_rom = u32(0x1900106b)
const n1_control = u32(0x1901106b)

@[inline]
fn (p &Port) ctl() u64 {
	return p.board.ports[0]
}

// The root port, 00:00.0, which answers whatever the link does.
@[inline]
fn (p &Port) root() u64 {
	return p.board.ecam
}

@[inline]
fn (p &Port) link_up() bool {
	return p.read32(p.ctl() + port_linksts) & linksts_up != 0
}

// Up, and not on its way there or back: only then does anything answer behind it.
@[inline]
fn (p &Port) link_settled() bool {
	return p.read32(p.ctl() + port_linksts) & (linksts_up | linksts_busy) == linksts_up
}

// Everything of Board that can be wrong without a register being read.
fn (mut p Port) board_valid() bool {
	b := unsafe { &p.board }
	for address in [b.ecam, b.rc, b.phy, b.phy_ctl, b.axi2af, b.aus5_top, b.aus5_aon, b.lane, b.i2axi,
		b.perst, b.dart, b.ports[0], b.ports[1], b.ports[2], b.ports[3], b.storage_ans, b.storage_nvme,
		b.storage_sart, b.storage_ps[0], b.storage_ps[1], b.storage_ps[2], b.storage_ps[3],
		b.storage_ps[4], b.storage_ps[5]]! {
		if address == 0 {
			return p.fail('a register block is missing', 0, 0)
		}
	}
	if b.phy_span < 0x4004 || b.axi2af_span < 0x444
		|| b.port_span < port_msimap + 4 * msimap_entries || b.dart_span < 0x1800 {
		return p.fail('a register block is short', 0, 0)
	}
	if !valid_tunables(b.axi2af_tunables, b.axi2af_span)
		|| !valid_tunables(b.phy_tunables, b.phy_span)
		|| !valid_tunables(b.config_tunables, b.port_span)
		|| !valid_tunables(b.rc_tunables, 0x1000) || !valid_tunables(b.gen3_tunables, 0x1000)
		|| !valid_tunables(b.gen4_tunables, 0x1000) || !valid_tunables(b.gen5_tunables, 0x1000) {
		return p.fail('a list of tunables is missing or out of its window', 0, 0)
	}
	if b.window_bus & 0xfffff != 0 || b.window_size < windows_end
		|| b.window_bus + b.window_size > 0x100000000 || b.window_cpu == 0 {
		return p.fail('the window of the bus is not usable', 0, 0)
	}
	if !p.tables_valid() {
		return p.fail('no memory for the tables of the DART', 0, 0)
	}
	if !p.messages_valid() {
		return p.fail('no memory for messages, or a doorbell in its way', 0, u32(b.doorbell))
	}
	return true
}

// A: the power closure. All of the rest of it must be on already.
fn (mut p Port) stage_a() bool {
	p.stage = .power
	perst := p.read32(p.board.perst)
	if !p.link_up() && perst & gpio_perst_mask != gpio_perst_low {
		return p.fail('PERST# is not held as iBoot leaves it', p.board.perst, perst)
	}
	for i in 0 .. kept_domains.len {
		if p.hw.domain_on(p.hw.context, kept_domains[i]) != 1 {
			return p.fail(kept_domains[i], 0, 0)
		}
	}
	for i in 0 .. raised_domains.len {
		if !p.hw.domain_raise(p.hw.context, raised_domains[i]) {
			return p.fail(raised_domains[i], 0, 0)
		}
	}
	// macOS waits here.
	return p.wait_clear('AUS5 top', p.board.aus5_top + 0x94, 1 << 1, 100000)
}

// S: the PHY and root complex all general-purpose ports share. Only with none of them
// linked: it would drop the link.
fn (mut p Port) stage_s() bool {
	p.stage = .shared
	b := unsafe { &p.board }
	for i in 0 .. gp_ports {
		value := p.read32(b.ports[i] + port_linksts)
		if value & linksts_up != 0 {
			return p.fail('another port has a link', b.ports[i] + port_linksts, value)
		}
	}
	cold := p.read32(b.phy_ctl + 8)
	if cold != 0 {
		return p.fail('the shared PHY is not cold', b.phy_ctl + 8, cold)
	}
	if !(p.change('AUS5 aon', b.aus5_aon + 0x5c, 0, 1 << 2)
		&& p.tune('AXI2AF tunables', b.axi2af_tunables, b.axi2af, true)) {
		return false
	}
	p.write32(b.rc + 0x04, 0) // lane-cfg 0
	lanes := p.read32(b.rc + 0x04)
	if lanes != 0 {
		return p.fail('lane configuration', b.rc + 0x04, lanes)
	}
	// The PHY starts: Gen5, then the reference clock, then the root complex.
	if !(p.tune('PHY tunables', b.phy_tunables, b.phy, false)
		&& p.wait_set('refclk', b.phy + 0x4000, 1 << 31, 250000)
		&& p.change('PHY control bit 4', b.phy_ctl + 4, 0, 1 << 4)
		&& p.wait_set('PHY status bit 4', b.phy_ctl + 8, 1 << 4, 250000)
		&& p.change('PHY control bit 5', b.phy_ctl + 4, 1 << 5, 0)
		&& p.wait_set('PHY status bit 0', b.phy_ctl + 8, 1 << 0, 250000)
		&& p.change('refclk enable', b.phy + 0x4000, 0, 1 << 0)
		&& p.change('PHY control bit 27', b.phy_ctl, 0, 1 << 27)) {
		return false
	}
	p.write32(b.rc + 0x54, 0x140)
	return p.change('root complex run', b.rc + 0x50, 0, 1 << 0)
		&& p.wait_set('root complex ready', b.rc + 0x58, 1 << 0, 250000)
}

// Whether S has been done, by whoever it was.
fn (p &Port) shared_started() bool {
	return p.read32(p.board.phy_ctl + 8) & (1 << 4) != 0 && p.read32(p.board.rc + 0x58) & 1 != 0
}

// B: the port's reset table. `tables` clears the routes and the MSI map on the way, as
// Linux does when it resets a port that had them; a cold port's are left alone (m1n1).
fn (mut p Port) reset_table(tables bool) {
	for i in 0 .. reset_offsets.len {
		if tables && i == reset_early {
			for slot in 0 .. rid2sid_entries {
				p.write32(p.ctl() + port_rid2sid + u64(4 * slot), 0)
			}
			for slot in 0 .. msimap_entries {
				p.write32(p.ctl() + port_msimap + u64(4 * slot), 0)
			}
		}
		p.write32(p.ctl() + u64(reset_offsets[i]), reset_values[i])
	}
}

fn (mut p Port) stage_b() bool {
	p.stage = .reset
	link := p.read32(p.ctl() + port_linksts)
	ltssm := p.read32(p.ctl() + port_ltssm)
	if link & linksts_up != 0 || ltssm & 1 != 0 {
		return p.fail('the port has a link or is training', p.ctl() + port_linksts, link)
	}
	if !p.shared_started() {
		return p.fail('the shared PHY is not running', p.board.phy_ctl + 8,
			p.read32(p.board.phy_ctl + 8))
	}
	p.reset_table(false)
	// Commands and write-one-to-clear registers among them do not read back as written:
	// this is what the sequence needs of them.
	if p.read32(p.ctl() + port_ltssm) & 1 != 0 || p.read32(p.ctl() + port_msicfg) & 1 != 0
		|| p.read32(p.ctl() + port_appclk) & 1 != 0 {
		return p.fail('the reset table did not take', p.ctl() + port_appclk,
			p.read32(p.ctl() + port_appclk))
	}
	reset := p.read32(p.ctl() + port_reset)
	if reset & 0x10001 != 0x10000 {
		return p.fail('the reset table did not take', p.ctl() + port_reset, reset)
	}
	return true
}

// C: the port's tunables, its clock, and it out of its reset.
fn (mut p Port) stage_c() bool {
	p.stage = .enable
	ctl := p.ctl()
	return p.tune('port tunables', p.board.config_tunables, ctl, false)
		&& p.change('APPCLK', ctl + port_appclk, 0, 1 << 0)
		&& p.wait('pipe reset status', ctl + port_clkrst, 0x10001, 0x10001, false, 10000)
		&& p.change('reset bit 0', ctl + port_reset, 0, 1 << 0)
		&& p.wait_set('pipe reset status bit 0', ctl + port_clkrst, 1 << 0, 20000)
		&& p.change('reset bit 16', ctl + port_reset, 1 << 16, 0)
		&& p.wait_set('port ready', ctl + port_status, 1 << 0, 250000)
		&& p.change('APPCLK bit 8', ctl + port_appclk, 0, 1 << 8)
		&& p.wait_clear('port busy', ctl + port_linksts, linksts_busy, 250000)
}

// A capability of a function, by its ID, walked in whole words; 0 if there is none.
fn (p &Port) capability(config u64, id u32) u32 {
	mut at := p.read32(config + 0x34) & 0xfc
	for _ in 0 .. 48 {
		if at < 0x40 {
			return 0
		}
		header := p.read32(config + at)
		if header & 0xff == id {
			return at
		}
		at = (header >> 8) & 0xfc
	}
	return 0
}

// D: the root port's tunables and a Gen3 x1 link, the read-only registers open for it.
// Linux makes the same of LNKCTL with a 32-bit write, which clears what LNKSTA has
// latched as well; this is m1n1's, of 16 bits.
fn (mut p Port) stage_d() bool {
	p.stage = .configure
	root := p.root()
	cap := p.capability(root, 0x10)
	if cap == 0 {
		return p.fail('the root port is not PCI Express', root + 0x34, p.read32(root + 0x34))
	}
	p.root_pcie = cap
	b := unsafe { &p.board }
	// What is behind the three selections does not read back through the same offsets.
	if !(p.change('DBI write enable', root + dbi_ro_wr_en, 0, 1 << 0)
		&& p.tune('root port tunables', b.rc_tunables, root, false)
		&& p.change('shadow select', root + dbi_shadow_sel, 3 << 24, 0)) {
		return false
	}
	p.apply(b.gen3_tunables, root)
	if !p.change('shadow select', root + dbi_shadow_sel, 3 << 24, 1 << 24) {
		return false
	}
	p.apply(b.gen4_tunables, root)
	if !p.change('shadow select', root + dbi_shadow_sel, 3 << 24, 0) {
		return false
	}
	p.apply(b.gen5_tunables, root)
	if !p.change('Gen3 equalisation', root + dbi_gen3_eq, 0, 1 << 0) {
		return false
	}
	speeds := p.read32(root + cap + 0x2c)
	if speeds & (1 << 3) == 0 {
		return p.fail('Gen3 is not on offer', root + cap + 0x2c, speeds)
	}
	target := root + cap + 0x30
	p.write16(target, (p.read16(target) & ~u16(0xf)) | 3)
	if p.strict && p.read16(target) & 0xf != 3 {
		return p.fail('target link speed', target, p.read16(target))
	}
	if !(p.change('link width', root + dbi_link_width, 0x3f << 16, 1 << 16)
		&& p.change('lanes', root + dbi_gen2_ctrl, 0x1f << 8, 1 << 8)
		&& p.change('link capability', root + cap + 0x0c, 0x3f << 4, 1 << 4)
		&& p.change('DBI write lock', root + dbi_ro_wr_en, 1 << 0, 0)) {
		return false
	}
	control := root + cap + 0x10
	p.write16(control, p.read16(control) | 0x400)
	if !p.change('speed change', root + dbi_gen2_ctrl, 0, 1 << 17) {
		return false
	}
	// The interrupt translation, which reads back 0.
	p.write32(b.i2axi + 0x80, 1)
	return true
}

// PERST# as a GPIO output at a level.
fn (mut p Port) set_perst(released bool) bool {
	pad := p.board.perst
	old := p.read32(pad)
	if old & gpio_perst_lock != 0 {
		return p.fail('the pad of PERST# is locked', pad, old)
	}
	want := (old & ~gpio_perst_mask) | gpio_perst_low | if released { u32(1) } else { u32(0) }
	p.write32(pad, want)
	value := p.read32(pad)
	if (value ^ want) & gpio_perst_mask != 0 {
		return p.fail('PERST#', pad, value)
	}
	return true
}

// E: the lane's clocks, PERST# off no sooner than the board asks for, and the training.
// The waits are the longer ones of m1n1 and Linux.
fn (mut p Port) stage_e() bool {
	p.stage = .link
	lane := p.board.lane
	if p.strict {
		value := p.read32(lane)
		if value & (1 << 28) != 0 {
			return p.fail('the lane', lane, value)
		}
	}
	if !(p.change('lane clock 0', lane, 0, 1 << 0)
		&& p.wait_set('lane clock 0', lane, 1 << 2, 500000)
		&& p.change('lane clock 1', lane, 0, 1 << 1)
		&& p.wait_set('lane clock 1', lane, 1 << 3, 500000)
		&& p.change('lane reference buffer', lane, 1 << 4, 0)) {
		return false
	}
	p.delay_us(1000)
	if !(p.change('lane reference clock', lane, 0, 1 << 9)
		&& p.change('lane reference clock', lane, 0, 1 << 10)) {
		return false
	}
	p.delay_us(if p.board.refclk_to_perst_us > 1000 {
		p.board.refclk_to_perst_us
	} else {
		u32(1000)
	})
	if !(p.set_perst(true) && p.change('LTSSM', p.ctl() + port_ltssm, 0, 1 << 0)
		&& p.wait_set('link up', p.ctl() + port_linksts, linksts_up, p.board.link_timeout_us)) {
		return false
	}
	// PCIe r5.0, 6.6.1.
	p.sleep_ms(p.board.link_settle_ms)
	return true
}

// F: bus numbers, and who is there.
fn (mut p Port) stage_f() bool {
	p.stage = .numbers
	status := p.read32(p.ctl() + port_status)
	if status & 1 == 0 || !p.link_up() {
		return p.fail('the port is not ready or has no link', p.ctl() + port_status, status)
	}
	cap := p.capability(p.root(), 0x10)
	if cap == 0 {
		return p.fail('the root port is not PCI Express', p.root() + 0x34, p.read32(p.root() + 0x34))
	}
	p.root_pcie = cap
	link := p.read16(p.root() + cap + 0x12)
	p.link_speed = link & 0xf
	p.link_width = (link >> 4) & 0x3f
	numbers := p.read32(p.root() + 0x18)
	p.bus = (numbers >> 8) & 0xff
	if p.bus != 0 {
		// A port found trained keeps its number. One behind each port is all there is.
		if numbers & 0xff != 0 || (numbers >> 16) & 0xff != p.bus || p.bus > gp_ports {
			return p.fail('bus numbers as found', p.root() + 0x18, numbers)
		}
	} else {
		p.bus = 1
		want := (numbers & 0xff000000) | 0x00010100
		p.write32(p.root() + 0x18, want)
		got := p.read32(p.root() + 0x18)
		if got != want {
			return p.fail('bus numbers', p.root() + 0x18, got)
		}
	}
	identity := p.read32(p.config(0))
	if identity != n1_rom && identity != n1_control {
		return p.fail('the endpoint is no N1', p.config(0), identity)
	}
	p.function[0].identity = identity
	return true
}

// G: read only. What m1n1 leaves behind is checked, and what Linux checks before it
// takes a port over.
fn (mut p Port) stage_g() bool {
	p.stage = .adoption
	ctl := p.ctl()
	for i in 0 .. rid2sid_entries {
		address := ctl + port_rid2sid + u64(4 * i)
		value := p.read32(address)
		if value & rid2sid_valid != 0 {
			return p.fail('a route is there already', address, value)
		}
	}
	for i in 0 .. 8 {
		address := p.board.ecam + (u64(p.bus) << 20) + (u64(i) << 12)
		if p.read32(address) == 0xffffffff {
			continue
		}
		command := p.read32(address + 4)
		if command & 7 != 0 {
			return p.fail('a function decodes or masters already', address + 4, command)
		}
	}
	for offset in [u64(0x200), 0x208, 0xc00]! {
		value := p.read32(p.board.dart + offset)
		if value != 0 {
			return p.fail('the DART is not as iBoot leaves it', p.board.dart + offset, value)
		}
	}
	return p.adoptable()
}

fn (mut p Port) expect(what string, address u64, mask u32, want u32) bool {
	value := p.read32(address)
	if value & mask != want {
		return p.fail(what, address, value)
	}
	return true
}

fn (mut p Port) adoptable() bool {
	ctl := p.ctl()
	root := p.root()
	if !(p.expect('root complex run', p.board.rc + 0x50, 1, 1)
		&& p.expect('root complex ready', p.board.rc + 0x58, 1, 1)
		&& p.expect('port ready', ctl + port_status, 1, 1)
		&& p.expect('link', ctl + port_linksts, linksts_up | linksts_busy, linksts_up)
		&& p.expect('LTSSM', ctl + port_ltssm, 1, 1)
		&& p.expect('APPCLK', ctl + port_appclk, 0x101, 0x101)
		&& p.expect('port reset', ctl + port_reset, 0x10001, 1)
		&& p.expect('lane', p.board.lane, 0x1000061f, 0x60f)
		&& p.expect('the root port is another', root, 0xffffffff, apple_root_port)
		&& p.expect('secondary bus reset', root + 0x3c, 0x40 << 16, 0)
		&& p.expect('link width', root + p.root_pcie + 0x10, 0x0bf00000, 0x00100000)) {
		return false
	}
	if p.link_speed < 1 || p.link_speed > 3 {
		return p.fail('link speed', root + p.root_pcie + 0x12, p.link_speed)
	}
	return p.endpoint_plain(0)
}

// A function with a type 0 header, capabilities that end, and no interrupt by message
// enabled. Where its PCI Express, power management and MSI capabilities are is kept; MSI
// with 64 bits of address, as Linux asks of the T8142's.
fn (mut p Port) endpoint_plain(function int) bool {
	config := p.config(function)
	header := p.read32(config + 0x0c)
	if (header >> 16) & 0x7f != 0 {
		return p.fail('the header of the endpoint', config + 0x0c, header)
	}
	mut at := p.read32(config + 0x34) & 0xff
	mut f := unsafe { &p.function[function] }
	f.pcie = 0
	f.pm = 0
	f.msi = 0
	for _ in 0 .. 48 {
		if at == 0 {
			break
		}
		if at < 0x40 || at & 3 != 0 {
			return p.fail('the capabilities of the endpoint', config + 0x34, at)
		}
		word := p.read32(config + at)
		match word & 0xff {
			0x01 {
				f.pm = at
			}
			0x10 {
				f.pcie = at
			}
			0x05 {
				f.msi = at
				if word & (1 << 16) != 0 {
					return p.fail('MSI is enabled', config + at, word)
				}
				if word & (0x80 << 16) == 0 {
					return p.fail('MSI without 64 bits of address', config + at, word)
				}
			}
			0x11 {
				if word & (u32(1) << 31) != 0 {
					return p.fail('MSI-X is enabled', config + at, word)
				}
			}
			else {}
		}
		at = (word >> 8) & 0xff
	}
	if at != 0 || f.msi == 0 || f.pcie == 0 || f.pm == 0 {
		return p.fail('the capabilities of the endpoint', config + 0x34, at)
	}
	return true
}

// From whatever iBoot left to an N1 whose first function answers, is routed and
// translated, and reaches no memory. Once: what it stops at stays.
pub fn (mut p Port) open() bool {
	if p.opened {
		return false
	}
	p.opened = true
	p.strict = true
	p.stage = .board
	if !p.board_valid() {
		return false
	}
	if !p.bring_up() || !p.set_up() {
		p.close_dma()
		return false
	}
	p.stage = .done
	p.ready = true
	return true
}

fn (mut p Port) bring_up() bool {
	if !p.storage_check(true) {
		return false
	}
	down := !p.link_up()
	if down || p.read32(p.board.rc + 0x58) & 1 == 0 {
		// m1n1 does this for every domain when it starts (pmgr_init).
		p.stage = .power
		for i in 0 .. kept_domains.len {
			if !p.hw.domain_settle(p.hw.context, kept_domains[i]) {
				return p.fail(kept_domains[i], 0, 0)
			}
		}
		if !(p.storage_check(false) && p.stage_a() && p.storage_check(false)) {
			return false
		}
		if !p.shared_started() && !(p.stage_s() && p.storage_check(false)) {
			return false
		}
	}
	if down {
		p.stage = .reset
		for level in 0 .. 2 {
			if !p.hw.endpoint_reset(p.hw.context, u32(level)) {
				return p.fail('function-reset', 0, u32(level))
			}
			p.sleep_ms(p.board.reset_level_ms)
		}
		p.sleep_ms(p.board.reset_settle_ms)
		if !(p.stage_b() && p.stage_c() && p.stage_d() && p.stage_e()) {
			return false
		}
	} else {
		p.adopted = true
	}
	return p.stage_f() && p.storage_check(false) && p.stage_g()
}
