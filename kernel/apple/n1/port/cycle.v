// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The N1's ROM has loaded the firmware, which now runs and must come back on a new link:
// its first function is stopped and put to sleep, the link taken down, the port reset
// and trained as the first time, and what both ends had in configuration space put back.
// PERST# is asserted and released around it, and the firmware runs on.
//
// Around the port reset it is centauri_t6050_port_cycle of Linux's centauri_pci.c, the
// reset itself apple_pcie_t6050_reset_root_port of pcie-apple.c (both GPL-2.0), and the
// order configuration space is restored in is pci_restore_state()'s. Of the port nothing
// is read back here that Linux does not, and its own MSI setup is not restored, for there
// is none: the messages go to memory (messages.v).
module port

const port_pme_turn_off = u64(0x088)
const port_outstanding = u64(0x820)
const port_drain = u64(0x13c)
const linksts_l2 = u32(1) << 6

const pm_state = u16(0x0003)
const pm_d3hot = u16(0x0003)
const pm_pme = u16(0x0100)

// PCI Express controls as pci_save_pcie_state() has them, without the slot's: device,
// link, root (of a root port), device 2, link 2.
const pcie_controls = [u32(0x08), 0x10, 0x1c, 0x28, 0x30]!
const pcie_root_control = 2

// True when the first function answers as before.
pub fn (mut p Port) cycle() bool {
	if !p.ready || p.enumerated || !p.function[0].decoding || !p.link_settled() {
		return false
	}
	p.stop = Stop{}
	p.strict = false
	// Whoever asks meanwhile is told that nothing is there.
	p.ready = false
	if !p.take_down_and_up() {
		p.close_dma()
		return false
	}
	p.stage = .done
	p.ready = true
	return true
}

fn (mut p Port) take_down_and_up() bool {
	p.stage = .quiesce
	config := p.config(0)
	pm := config + p.function[0].pm + 4
	p.save(p.root(), p.root_pcie, true)
	p.save(config, p.function[0].pcie, false)
	command := p.read16(config + 4)
	if !p.stop_dma(0) {
		return p.fail('the endpoint does not stop', config + 4, p.read16(config + 4))
	}
	control := p.read16(pm)
	p.write16(pm, (control & ~pm_state) | pm_d3hot | pm_pme)
	p.sleep_ms(10)
	if !p.reset_root_port() {
		return false
	}
	p.stage = .restore
	p.restore(p.root(), p.root_pcie, true)
	identity := p.read32(config)
	if identity != n1_rom && identity != n1_control {
		return p.fail('the N1 did not come back', config, identity)
	}
	p.function[0].identity = identity
	if !p.still_translated() {
		return false
	}
	p.restore(config, p.function[0].pcie, false)
	// Where Linux does it, and once more where its driver does, when the N1 is awake.
	if !p.restore_messages(0) {
		return false
	}
	p.stage = .restore
	p.write16(pm, control & ~pm_state)
	p.sleep_ms(10)
	p.write16(config + 4, command)
	got := p.read16(config + 4)
	if got != command {
		return p.fail('the command of the endpoint', config + 4, got)
	}
	if !p.restore_messages(0) {
		return false
	}
	link := p.read16(p.root() + p.root_pcie + 0x12)
	p.link_speed = link & 0xf
	p.link_width = (link >> 4) & 0x3f
	return p.storage_check(false)
}

// Not Linux's, which trusts in it: the DART has kept its setup, that nothing has written
// again. Looked at before anybody may reach memory.
fn (mut p Port) still_translated() bool {
	stream := u64(stream_of(0))
	root := u32((p.board.tables_address >> page_shift) << 2) | 1
	return p.expect('the root of a stream', p.board.dart + dart_ttbr + 4 * stream, 0xffffffff, root)
		&& p.expect('the control of a stream', p.board.dart + dart_tcr + 4 * stream, tcr_mode,
			p.stream_control())
}

fn (mut p Port) reset_root_port() bool {
	root := p.root()
	ctl := p.ctl()
	lane := p.board.lane
	route := p.read32(ctl + port_rid2sid + 4 * u64(stream_of(0)))
	// The bridge passes nothing and the bus has no number while the link is down.
	p.write16(root + 4, 0)
	p.write32(root + 0x18, p.read32(root + 0x18) & 0xff0000ff)
	if !p.link_to_l2() || !p.set_perst(false) {
		return false
	}
	p.write32(lane, p.read32(lane) & ~(u32(1) << 31))
	if !p.port_disable() {
		return false
	}
	p.stage = .reset
	p.reset_table(true)
	reset := p.read32(ctl + port_reset)
	if reset & (1 << 16) == 0 {
		return p.fail('the reset table did not take', ctl + port_reset, reset)
	}
	if !p.stage_c() || !p.stage_d() {
		return false
	}
	// The route back, before anything can come up the link.
	p.stage = .restore
	address := ctl + port_rid2sid + 4 * u64(stream_of(0))
	p.write32(address, route)
	if !p.expect('a route', address, 0xffffffff, route) {
		return false
	}
	p.write32(p.board.i2axi + 0x80, 1)
	p.read32(p.board.i2axi + 0x84)
	if !p.stage_e() {
		return false
	}
	p.write32(ctl + port_intstat, 0xffffffff)
	return true
}

// PME_Turn_Off and the link in L2. Both are waited for even if the first does not come:
// the N1 may take the message and never get to L2.
fn (mut p Port) link_to_l2() bool {
	p.stage = .turn_off
	ctl := p.ctl()
	p.write32(ctl + port_appclk, p.read32(ctl + port_appclk) | (1 << 8))
	p.write32(ctl + port_pme_turn_off, 0x11)
	sent := p.wait_clear('PME_Turn_Off', ctl + port_pme_turn_off, 1, 500000)
	down := p.wait_set('L2', ctl + port_linksts, linksts_l2, 500000)
	return sent && down
}

// The link idle, the endpoint held in reset, and the port and its lane's clocks stopped.
fn (mut p Port) port_disable() bool {
	p.stage = .disable
	ctl := p.ctl()
	lane := p.board.lane
	reset := ctl + port_reset
	if p.read32(ctl + port_status) & (1 << 2) == 0
		&& !p.wait_set('port idle', ctl + port_outstanding, 1 << 2, 10000) {
		return false
	}
	if !p.wait_either('port outstanding', ctl + port_outstanding, 0x1ff, 0xff0000, 10000) {
		return false
	}
	p.change('', ctl + port_drain, 0, 1 << 8)
	if !p.wait('link out of L1', p.root() + dbi_debug0, 0x3f, 0x14, false, 5000)
		|| !p.wait_set('pipe reset status', ctl + port_clkrst, 1 << 0, 10000) {
		return false
	}
	p.change('', reset, 0, 1 << 24)
	if !p.wait_set('pipe reset status bit 16', ctl + port_clkrst, 1 << 16, 2000) {
		return false
	}
	p.change('', reset, 0, 1 << 16)
	p.delay_us(1)
	p.change('', reset, 1 << 0, 0)
	p.delay_us(1)
	p.change('', reset, 1 << 24, 0)
	p.change('', ctl + port_drain, 1 << 8, 0)
	p.change('', lane, u32(1) << 31, 0)
	p.change('', lane, 1 << 10, 0)
	p.change('', lane, 1 << 9, 0)
	p.change('', lane, 0, 1 << 4)
	p.change('', lane, 1 << 0, 0)
	p.change('', lane, 1 << 1, 0)
	p.write32(ctl + port_intstat, 0xffffffff)
	p.change('', ctl + port_appclk, 1 << 0, 0)
	return p.wait_clear('port stopped', ctl + port_status, 1 << 0, 250000)
}

fn (mut p Port) wait_either(what string, address u64, first u32, second u32, us u32) bool {
	start := p.hw.now_us(p.hw.context)
	for {
		value := p.read32(address)
		if value & first == 0 || value & second == 0 {
			return true
		}
		if p.hw.now_us(p.hw.context) - start >= us {
			return p.fail(what, address, value)
		}
		p.delay_us(1)
	}
	return false
}

fn (mut p Port) save(config u64, capability u32, root bool) {
	first := if root { 0 } else { pcie_controls.len }
	for i in 0 .. pcie_controls.len {
		if root || i != pcie_root_control {
			p.saved_pcie[first + i] = p.read16(config + capability + pcie_controls[i])
		}
	}
	for i in 0 .. 16 {
		value := p.read32(config + u64(4 * i))
		if root {
			p.saved_root[i] = value
		} else {
			p.saved[i] = value
		}
	}
}

// The controls of PCI Express, then the header from its end, so that the command comes
// after all it depends on. Only what differs is written, but the bridge's prefetchable
// window always. The two words that share 32 bits with status are written as words.
fn (mut p Port) restore(config u64, capability u32, root bool) {
	first := if root { 0 } else { pcie_controls.len }
	for i in 0 .. pcie_controls.len {
		if root || i != pcie_root_control {
			p.write16(config + capability + pcie_controls[i], p.saved_pcie[first + i])
		}
	}
	for i := 15; i >= 0; i-- {
		// Who it is and what it is may have changed with the firmware, and nobody can
		// write them: Linux tries.
		if i == 0 || i == 2 || i == 13 || (!root && (i == 10 || i == 11)) {
			continue
		}
		address := config + u64(4 * i)
		want := if root { p.saved_root[i] } else { p.saved[i] }
		if i == 1 || (root && i == 7) {
			if p.read16(address) != u16(want) {
				p.write16(address, u16(want))
			}
			continue
		}
		if (root && i >= 9 && i <= 11) || p.read32(address) != want {
			p.write32(address, want)
		}
		// A BAR that does not take at once is written again, ten times.
		if !root && i >= 4 && i <= 9 {
			for _ in 0 .. 10 {
				if p.read32(address) == want {
					break
				}
				p.sleep_ms(1)
				p.write32(address, want)
			}
		}
	}
}

// For a restart: one with the link alive may not come back (Linux, apple_pcie_shutdown).
// The functions silent and stopped, the bridge closed, the link in L2, PERST# asserted
// and the port and its clocks stopped, as iBoot leaves them. Every step is taken even if
// one before it was not.
pub fn (mut p Port) park() {
	if p.bus == 0 || !p.bridged {
		return
	}
	up := p.link_up()
	p.ready = false
	p.strict = false
	p.bridged = false
	if p.behind_answers() {
		for function in 0 .. functions {
			if p.function[function].decoding {
				p.silence(function)
				p.stop_dma(function)
			}
		}
	}
	p.write16(p.root() + 4, 0)
	p.write32(p.root() + 0x18, p.read32(p.root() + 0x18) & 0xff0000ff)
	if up {
		p.link_to_l2()
	}
	p.set_perst(false)
	p.write32(p.board.lane, p.read32(p.board.lane) & ~(u32(1) << 31))
	p.port_disable()
}
