// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Port 0 of the T6050's apcie0 as the references describe it, and what they forbid:
// the registers, what they do to each other and how long that takes, and a list of
// everything done to them that m1n1's pcie_t6050.c, Linux's pcie-apple.c, apple-dart.c
// and centauri_pci.c do not do or not then. It shares no constant with the kernel's
// files: offsets and bits are written down here once more, from those references.
//
// Time passes only with delays and with each access. A register that answers "soon"
// counts from the write that makes it.
module port

const mw_ecam = u64(0x10_0000_0000)
const mw_rc = u64(0x11_0000_0000)
const mw_phy = u64(0x12_0000_0000)
const mw_phy_ctl = u64(0x13_0000_0000)
const mw_axi2af = u64(0x14_0000_0000)
const mw_top = u64(0x15_0000_0000)
const mw_aon = u64(0x16_0000_0000)
const mw_port = u64(0x17_0000_0000) // four of them, a MiB apart
const mw_lane = u64(0x18_0000_0000)
const mw_i2axi = u64(0x19_0000_0000)
const mw_perst = u64(0x1a_0000_0140)
const mw_dart = u64(0x1b_0000_0000)
const mw_ans = u64(0x1c_0000_0000)
const mw_nvme = u64(0x1d_0000_0000)
const mw_sart = u64(0x1e_0000_0000)
const mw_ps = u64(0x1f_0000_0000)
const mw_bar = u64(0x20_0000_0000)
const mw_window_bus = u64(0x80000000)
const mw_window_cpu = u64(0xb_8000_0000)
const mw_window_size = u64(0x40000000)
const mw_tables = u64(0x100_4000_0000)
const mw_table_pages = 27
const mw_messages = u64(0x100_6000_0000)
const mw_doorbell = u64(0xfffff000)

enum Where {
	root
	endpoint
	rc
	phy
	phy_ctl
	axi2af
	top
	aon
	port
	other_port
	lane
	i2axi
	perst
	dart
	storage
	power
	bar
	nowhere
}

struct Access {
mut:
	place  Where
	index  int // the function, or the port
	offset u64
	width  int
	value  u32
	// What was there, as it would have been read.
	old u32
	at  u64
}

@[heap]
struct Model {
mut:
	port  Port
	clock u64 = 1000
	regs  map[u64]u32
	// What should not have happened, and what was written.
	violations []string
	trace      []Access
	powered    []string
	settled    []string
	resets     []u64
	levels     []u32
	// Domains.
	domains map[string]int
	// Clocks and times of what makes others.
	top_clear      u64
	shared_phy     u64
	status4        u64
	status0        u64
	rc_run         u64
	port_run       u64
	reset_at       u64
	ready_at       u64
	stopped_at     u64
	refclk_at      u64
	perst_up       bool
	perst_at       u64
	training_at    u64
	up             bool
	up_at          u64
	l2             bool
	turned_off     u64
	tlb_until      u64
	barriers       int
	published      u64
	flushed        []u32
	cycles         int
	cycling        bool
	firmware       bool
	identity       u32  = 0x1900106b
	wide           bool = true
	plain          bool
	pending        [3]int
	bars_there     [3]bool
	table_memory   voidptr
	message_memory voidptr
	// Messages that arrived, as (function, data), and whether the machine is going down.
	arrived          [][]u32
	told_after_cycle bool
	parking          bool
	ram              map[u64]u64
	mapped           map[u64]u64
	// What is made to go wrong.
	never_links  bool
	never_drains bool
	never_l2     bool
	never_ready  bool
	no_lane_ack  bool
	lost         bool
	// The write of this number does not take.
	ignore        int = -1
	storage_after string
	smc_refuses   int = -1
	one_bit       map[u64]u32
	// What a register reads as, whatever is done to it.
	frozen          map[u64]u32
	other_link      bool
	quiet           bool
	disturb_stage   Stage
	disturb_address u64
	disturb_value   u32
	disturb_done    bool
}

fn (mut m Model) wrong(what string) {
	if !m.quiet && m.violations.len < 40 {
		m.violations << '${m.clock}: ${what}'
	}
}

fn model_of(context voidptr) &Model {
	return unsafe { &Model(context) }
}

fn place_of(address u64) (Where, int, u64) {
	if address >= mw_ecam && address < mw_ecam + 0x500000 {
		offset := address - mw_ecam
		if offset < 0x1000 {
			return Where.root, 0, offset
		}
		if offset >= 0x100000 && offset < 0x108000 {
			return Where.endpoint, int((offset - 0x100000) >> 12), offset & 0xfff
		}
		return Where.nowhere, 0, offset
	}
	if address >= mw_port && address < mw_port + 0x400000 {
		index := int((address - mw_port) >> 20)
		return if index == 0 { Where.port } else { Where.other_port }, index, (address - mw_port) & 0xfffff
	}
	if address >= mw_bar && address < mw_bar + 0x3000_0000 {
		return Where.bar, int((address - mw_bar) >> 28), (address - mw_bar) & 0xfffffff
	}
	if address >= mw_ps && address < mw_ps + 24 {
		return Where.power, 0, address - mw_ps
	}
	if address == mw_perst {
		return Where.perst, 0, 0
	}
	for entry in [[mw_rc, u64(0x4000), 1], [mw_phy, u64(0x800000), 2], [mw_phy_ctl, u64(0x10),
		3], [mw_axi2af, u64(0x1000000), 4], [mw_top, u64(0x98), 5], [mw_aon, u64(0x60), 6],
		[mw_lane, u64(0x4000), 7], [mw_i2axi, u64(0x4000), 8], [mw_dart, u64(0x20000), 9],
		[mw_ans, u64(0x8118), 10], [mw_nvme, u64(0x1304), 10], [mw_sart, u64(0x100), 10]] {
		if address >= entry[0] && address < entry[0] + entry[1] {
			place := match entry[2] {
				1 { Where.rc }
				2 { Where.phy }
				3 { Where.phy_ctl }
				4 { Where.axi2af }
				5 { Where.top }
				6 { Where.aon }
				7 { Where.lane }
				8 { Where.i2axi }
				9 { Where.dart }
				else { Where.storage }
			}
			return place, 0, address - entry[0]
		}
	}
	return Where.nowhere, 0, address
}

// ---------------------------------------------------------------- what it starts as

fn tune_bytes(offset u32, mask u32, value u32) []u8 {
	mut bytes := []u8{}
	for cell in [offset, u32(4), mask, 0, value, 0] {
		for shift in [0, 8, 16, 24] {
			bytes << u8(cell >> shift)
		}
	}
	return bytes
}

struct Tune {
	offset u32
	mask   u32
	value  u32
}

const tune_axi2af = [Tune{0x0, 0x800000ff, 0x80000022}, Tune{0x4, 0x80ff00ff, 0x80020022},
	Tune{0x100, 0xff, 0x31}, Tune{0x310, 0x80800000, 0x80800000}, Tune{0x440, 0x800000ff, 0x80000007},
	Tune{0x4008, 1, 1}, Tune{0x20058, 0x30b, 0}]
const tune_phy = [Tune{0x20000, 0x4, 0}, Tune{0x10000, 0x10000000, 0}]
const tune_config = [Tune{0x140, 0x1, 0x1}, Tune{0x144, 0xffffff, 0x253770}, Tune{0x8a8, 1, 1},
	Tune{0x8ac, 1, 1}]
const tune_rc = [Tune{0x78, 0x7000, 0}, Tune{0x194, 2, 2}, Tune{0xb80, 0x7f3f3f, 0x7f1e1e}]
const tune_gen3 = [Tune{0x154, 0x0f0f0f0f, 0x05050505}, Tune{0x890, 0x03000000, 0},
	Tune{0x8a8, 0xffff0f, 0x10000}]
const tune_gen4 = [Tune{0x178, 0xffff, 0x5555}, Tune{0x890, 0x03000000, 0x01000000},
	Tune{0x8a8, 0xffff0f, 0x10000}]
const tune_gen5 = [Tune{0x1ac, 0xffff, 0x5555}, Tune{0x890, 0x03000000, 0x02000000},
	Tune{0x8a8, 0xffff0f, 0x10000}]

fn list_of(tunes []Tune) Tunables {
	mut bytes := []u8{}
	for tune in tunes {
		bytes << tune_bytes(tune.offset, tune.mask, tune.value)
	}
	kept := unsafe { &u8(malloc(bytes.len)) }
	unsafe { vmemcpy(kept, bytes.data, bytes.len) }
	return Tunables{
		data:   kept
		length: u32(bytes.len)
	}
}

const sart_words = 48

fn new_model() &Model {
	mut m := &Model{}
	for name in ['GPIO', 'APCIE_GP', 'FAB6_SOC', 'APHY_GP_AUS5_A'] {
		m.domains[name] = 1
	}
	for name in ['APCIE_SYS_GP', 'APCIE_PHY_SW', 'APHY_GP_AUS5'] {
		m.domains[name] = 0
	}
	m.regs[mw_phy_ctl + 0x04] = 0x20
	m.regs[mw_rc + 0x04] = 0
	m.regs[mw_lane] = 0x80000010
	m.regs[mw_perst] = 0x00040302
	m.regs[mw_top + 0x94] = 0x3
	m.regs[mw_aon + 0x5c] = 0x10
	m.regs[mw_i2axi + 0x84] = 0x1
	// The SSD, alive.
	m.regs[mw_ans + 0x44] = 0x10
	m.regs[mw_ans + 0x48] = 0x2
	m.regs[mw_ans + 0x8110] = 0x20001
	m.regs[mw_ans + 0x8114] = 0x20001
	m.regs[mw_nvme + 0x1300] = 0xde71ce55
	m.regs[mw_nvme + 0x14] = 0x460001
	m.regs[mw_nvme + 0x1c] = 1
	for i in 0 .. 6 {
		m.regs[mw_ps + u64(4 * i)] = if i == 4 { u32(0x1f0003ff) } else { u32(0xff) }
	}
	for i in 0 .. 16 {
		m.regs[mw_sart + u64(4 * i)] = u32(0x100 + i)
		m.regs[mw_sart + 0x60 + u64(4 * i)] = u32(0x200 + i)
		m.regs[mw_sart + 0xc0 + u64(4 * i)] = u32(0x300 + i)
	}
	// The DART: 16 KiB pages, 42 bits of either address, version 2.4, 19 streams.
	m.regs[mw_dart + 0x00] = 0x0e000000
	m.regs[mw_dart + 0x04] = 0x00110011
	m.regs[mw_dart + 0x08] = 0x2a2a0204
	m.regs[mw_dart + 0x0c] = 0x00130013
	m.regs[mw_dart + 0x210] = 2
	m.regs[mw_dart + 0x4000] = 4
	m.regs[mw_dart + 0x1000 + 4 * 16] = 2
	m.root_defaults()
	m.endpoint_defaults()
	pages := mw_table_pages
	memory := unsafe { malloc((pages + 1) * 0x4000) }
	start := (u64(memory) + 0x3fff) & ~u64(0x3fff)
	unsafe { vmemset(voidptr(start), 0, pages * 0x4000) }
	m.table_memory = voidptr(start)
	kept := unsafe { malloc(4 * 0x4000) }
	page := (u64(kept) + 0x3fff) & ~u64(0x3fff)
	unsafe { vmemset(voidptr(page), 0, 3 * 0x4000) }
	m.message_memory = voidptr(page)
	m.port = Port{
		hw:    Hardware{
			context:        voidptr(m)
			read16:         model_read16
			read32:         model_read32
			write16:        model_write16
			write32:        model_write32
			delay_us:       model_delay
			sleep_ms:       model_sleep
			now_us:         model_now
			barrier:        model_barrier
			domain_settle:  model_settle
			domain_on:      model_on
			domain_raise:   model_raise
			endpoint_reset: model_reset
			map_registers:  model_map
		}
		board: Board{
			ecam:               mw_ecam
			rc:                 mw_rc
			phy:                mw_phy
			phy_span:           0x800000
			phy_ctl:            mw_phy_ctl
			axi2af:             mw_axi2af
			axi2af_span:        0x1000000
			aus5_top:           mw_top
			aus5_aon:           mw_aon
			ports:              [mw_port, mw_port + 0x100000, mw_port + 0x200000, mw_port + 0x300000]!
			port_span:          0x8000
			lane:               mw_lane
			i2axi:              mw_i2axi
			perst:              mw_perst
			dart:               mw_dart
			dart_span:          0x20000
			window_bus:         mw_window_bus
			window_cpu:         mw_window_cpu
			window_size:        mw_window_size
			tables:             m.table_memory
			tables_address:     mw_tables
			tables_size:        u64(pages) * 0x4000
			messages:           m.message_memory
			messages_address:   mw_messages
			doorbell:           mw_doorbell
			axi2af_tunables:    list_of(tune_axi2af)
			phy_tunables:       list_of(tune_phy)
			config_tunables:    list_of(tune_config)
			rc_tunables:        list_of(tune_rc)
			gen3_tunables:      list_of(tune_gen3)
			gen4_tunables:      list_of(tune_gen4)
			gen5_tunables:      list_of(tune_gen5)
			storage_ans:        mw_ans
			storage_nvme:       mw_nvme
			storage_sart:       mw_sart
			storage_ps:         [mw_ps, mw_ps + 4, mw_ps + 8, mw_ps + 12, mw_ps + 16, mw_ps + 20]!
			refclk_to_perst_us: 100
		}
	}
	return m
}

// The root port, 00:00.0: capabilities PM at 0x40, MSI at 0x50, PCI Express at 0x70, a
// Gen5 x4 port before it is told otherwise.
fn (mut m Model) root_defaults() {
	base := mw_ecam
	m.regs[base + 0x00] = 0x100c106b
	m.regs[base + 0x04] = 0x00100000
	m.regs[base + 0x08] = 0x06040001
	m.regs[base + 0x0c] = 0x00010000
	m.regs[base + 0x18] = 0
	m.regs[base + 0x20] = 0x0000fff0
	m.regs[base + 0x24] = 0x0001fff1
	m.regs[base + 0x34] = 0x40
	m.regs[base + 0x3c] = 0x00000100
	m.regs[base + 0x40] = 0x00035001
	m.regs[base + 0x50] = 0x00807005
	m.regs[base + 0x70] = 0x00420010
	m.regs[base + 0x74] = 0x00008001
	m.regs[base + 0x78] = 0x00005810
	m.regs[base + 0x7c] = 0x00737845
	m.regs[base + 0x80] = 0x10000000
	m.regs[base + 0x9c] = 0x0180003e
	m.regs[base + 0xa0] = 0x00000005
	m.regs[base + 0x194] = 0x00002000
	m.regs[base + 0x710] = 0x00070120
	m.regs[base + 0x728] = 0x00000003
	m.regs[base + 0x80c] = 0x00010400
	m.regs[base + 0x890] = 0x00002000
	m.regs[base + 0xb80] = 0x00010101
}

fn function_base(function int) u64 {
	return mw_ecam + 0x100000 + (u64(function) << 12)
}

fn (mut m Model) endpoint_defaults() {
	for function in 0 .. 3 {
		base := function_base(function)
		for offset := u64(0); offset < 0x100; offset += 4 {
			m.regs[base + offset] = 0
		}
		m.regs[base + 0x00] = if function == 0 {
			m.identity
		} else {
			u32(0x1901106b) + u32(function) << 16
		}
		m.regs[base + 0x04] = 0x00100000
		m.regs[base + 0x08] = 0xff000001
		m.regs[base + 0x0c] = 0x00800000
		m.regs[base + 0x2c] = m.regs[base]
		m.regs[base + 0x34] = 0x40
		m.regs[base + 0x3c] = 0x000001ff
		m.regs[base + 0x40] = 0x48035001
		m.regs[base + 0x44] = 0x00000008
		m.regs[base + 0x50] = 0x008a7005
		m.regs[base + 0x70] = 0x00020010
		m.regs[base + 0x74] = 0x10008ee1
		m.regs[base + 0x78] = 0x00002810
		m.regs[base + 0x7c] = 0x00434813
		m.regs[base + 0x80] = 0x10000000
		m.regs[base + 0xa0] = 0x00000003
	}
}

// ---------------------------------------------------------------- time and the rest

fn model_delay(context voidptr, us u32) {
	mut m := model_of(context)
	m.clock += us
	m.settle_down()
}

fn model_sleep(context voidptr, ms u32) {
	model_delay(context, ms * 1000)
}

fn model_now(context voidptr) u64 {
	mut m := model_of(context)
	return m.clock
}

fn (m &Model) digest() u64 {
	mut sum := u64(1469598103934665603)
	words := unsafe { &u64(m.table_memory) }
	for i in 0 .. mw_table_pages * 2048 {
		word := unsafe { words[i] }
		if word != 0 {
			sum = (sum ^ (word + u64(i))) * 1099511628211
		}
	}
	return sum
}

fn model_barrier(context voidptr) {
	mut m := model_of(context)
	m.barriers++
	m.published = m.digest()
}

fn model_settle(context voidptr, name string) bool {
	mut m := model_of(context)
	if m.trace.len != 0 {
		m.wrong('a domain is settled after something was written')
	}
	m.settled << name
	return true
}

fn model_on(context voidptr, name string) int {
	mut m := model_of(context)
	if name !in m.domains {
		return -1
	}
	return m.domains[name] or { -1 }
}

fn model_raise(context voidptr, name string) bool {
	mut m := model_of(context)
	order := ['APCIE_SYS_GP', 'APCIE_PHY_SW', 'APHY_GP_AUS5']
	if m.powered.len >= 3 || order[m.powered.len] != name {
		m.wrong('${name} is raised, or not now')
	}
	for kept in ['GPIO', 'APCIE_GP', 'FAB6_SOC', 'APHY_GP_AUS5_A'] {
		if m.domains[kept] or { 0 } != 1 {
			m.wrong('${name} is raised while ${kept} is not on')
		}
	}
	m.powered << name
	if m.domains[name] or { 0 } < 0 {
		return false
	}
	m.domains[name] = 1
	m.top_clear = m.clock + 300
	return true
}

fn model_reset(context voidptr, level u32) bool {
	mut m := model_of(context)
	if m.smc_refuses == int(level) {
		return false
	}
	if m.levels.len >= 2 || level != u32(m.levels.len) {
		m.wrong('the pin of the SMC is driven to ${level}, or not now')
	}
	if level == 1 && m.resets.len == 1 && m.clock - m.resets[0] < 50_000 {
		m.wrong('the N1 was held in reset too shortly')
	}
	m.levels << level
	m.resets << m.clock
	return true
}

fn (m &Model) released() bool {
	return m.levels.len == 2 && m.levels[1] == 1
}

fn model_map(context voidptr, address u64, size u64) u64 {
	mut m := model_of(context)
	if address < mw_window_cpu || address + size > mw_window_cpu + mw_window_size {
		m.wrong('registers outside of the window are mapped')
		return 0
	}
	target := address - mw_window_cpu + mw_window_bus
	for function in 0 .. 3 {
		if u64(m.regs[function_base(function) + 0x10] & 0xfffffff0) == target {
			if size != 0x10000 {
				m.wrong('not all of a BAR is mapped, or more')
			}
			m.bars_there[function] = true
			return mw_bar + (u64(function) << 28)
		}
	}
	m.wrong('registers of nobody are mapped')
	return 0
}

// ---------------------------------------------------------------- consequences

fn (mut m Model) has(address u64, bits u32) bool {
	return m.regs[address] & bits == bits
}

fn (m &Model) all_on() bool {
	for name in ['APCIE_SYS_GP', 'APCIE_PHY_SW', 'APHY_GP_AUS5'] {
		if m.domains[name] or { 0 } != 1 {
			return false
		}
	}
	return true
}

fn (mut m Model) clocked() bool {
	return m.regs[mw_port + 0x800] & 1 != 0 && m.ready_at != 0 && m.clock >= m.ready_at
}

fn (m &Model) rc_runs() bool {
	return m.rc_run != 0 && m.clock >= m.rc_run
}

// What comes about by itself with time.
fn (mut m Model) settle_down() {
	if !m.up && m.training_at != 0 && m.clock >= m.training_at {
		m.up = true
		m.up_at = m.training_at
		m.l2 = false
		speed := if m.firmware { u32(3) } else { u32(1) }
		m.regs[mw_ecam + 0x80] = (m.regs[mw_ecam + 0x80] & 0xf000ffff) | ((speed | 0x10) << 16)
		m.regs[mw_ecam + 0x80c] &= ~(u32(1) << 17)
		m.regs[mw_ecam + 0x728] = 0x11
		if m.cycling {
			m.cycling = false
			m.cycles++
		}
	}
}

fn (mut m Model) try_to_train() {
	if m.up || m.training_at != 0 || m.never_links {
		return
	}
	if m.has(mw_port + 0x80, 1) && m.perst_up && m.released() && m.has(mw_lane, 0x603)
		&& m.clocked() {
		m.training_at = m.clock + 12_000
	}
}

fn (mut m Model) bus_number() u32 {
	return (m.regs[mw_ecam + 0x18] >> 8) & 0xff
}

// Whether a function answers configuration cycles now; those made while the link is
// down, or before its 100 ms are over, take the machine down.
fn (mut m Model) endpoint_answers(function int) bool {
	if !m.up {
		m.wrong('configuration space behind a link that is down')
		return false
	}
	if m.clock < m.up_at + 100_000 {
		m.wrong('configuration space before 100 ms of link')
		return false
	}
	if m.bus_number() != 1 || (m.regs[mw_ecam + 0x18] >> 16) & 0xff < 1 {
		m.wrong('configuration space before the bus has its number')
		return false
	}
	if m.lost {
		return false
	}
	return function == 0 || (function < 3 && m.firmware)
}

fn model_read32(context voidptr, address u64) u32 {
	mut m := model_of(context)
	return m.read(address, 4)
}

fn model_read16(context voidptr, address u64) u16 {
	mut m := model_of(context)
	if address & 1 != 0 {
		m.wrong('a read of 16 bits across words')
		return 0xffff
	}
	word := m.read(address & ~u64(3), 2)
	return u16(word >> (8 * (address & 2)))
}

fn (mut m Model) read(address u64, width int) u32 {
	m.clock++
	m.settle_down()
	place, index, offset := place_of(address)
	if address & 3 != 0 {
		m.wrong('a read of 32 bits at ${offset:x}')
		return 0xffffffff
	}
	if width == 2 && place !in [.root, .endpoint] {
		m.wrong('a read of 16 bits of ${place}')
	}
	value := m.peek(address, place, index, offset)
	return m.frozen[address] or { value }
}

// What a read gives, and what it counts as.
fn (mut m Model) peek(address u64, place Where, index int, offset u64) u32 {
	match place {
		.nowhere {
			m.wrong('a read of ${address:x}, where nothing is')
			return 0xffffffff
		}
		.rc {
			if !m.all_on() && offset != 0x58 {
				m.wrong('a read of the root complex without power')
			}
			if offset == 0x58 {
				return if m.rc_run != 0 && m.clock >= m.rc_run { u32(1) } else { u32(0) }
			}
		}
		.phy, .axi2af, .aon, .lane, .i2axi {
			if !m.all_on() {
				m.wrong('a read of ${place} without power')
			}
			if place in [.lane, .i2axi] && !m.rc_runs() {
				m.wrong('a read of ${place} before the root complex runs')
			}
			if place == .phy && offset == 0x4000 {
				good := if m.shared_phy != 0 && m.clock >= m.shared_phy {
					u32(1) << 31
				} else {
					u32(0)
				}
				return (m.regs[address] & 0x7fffffff) | good
			}
			if place == .lane && offset == 0 {
				mut value := m.regs[address] & ~u32(0xc)
				if value & 1 != 0 && !m.no_lane_ack {
					value |= 4
				}
				if value & 2 != 0 {
					value |= 8
				}
				return value
			}
		}
		.phy_ctl {
			if !m.all_on() && offset != 8 {
				m.wrong('a read of the PHY control without power')
			}
			if offset == 8 {
				mut value := u32(0)
				if m.status4 != 0 && m.clock >= m.status4 {
					value |= 0x10
				}
				// Transient.
				if m.status0 != 0 && m.clock >= m.status0 && m.clock < m.status0 + 5000 {
					value |= 1
				}
				return value
			}
		}
		.top {
			if !m.all_on() {
				m.wrong('a read of AUS5 top without power')
			}
			return if m.top_clear != 0 && m.clock >= m.top_clear { u32(1) } else { u32(3) }
		}
		.port, .other_port {
			return m.peek_port(address, index, offset)
		}
		.perst, .storage, .power {}
		.root {
			return m.peek_root(address, offset)
		}
		.endpoint {
			if !m.endpoint_answers(index) {
				return 0xffffffff
			}
			if offset == 0x78 && index < 3 {
				mut status := u32(0)
				if m.pending[index] > 0 && m.regs[address - 0x74] & 4 == 0 {
					if !m.never_drains {
						m.pending[index]--
					}
					status = 0x00200000
				}
				return (m.regs[address] & 0xffdfffff) | status
			}
			return m.regs[address] or { 0 }
		}
		.dart {
			return m.peek_dart(address, offset)
		}
		.bar {
			if !m.bars_there[index] || m.regs[function_base(index) + 4] & 2 == 0 || !m.up {
				m.wrong('registers of function ${index}, which does not answer')
				return 0xffffffff
			}
			if !m.signals(index) {
				m.wrong('registers of function ${index}, which has no way for its messages')
			}
		}
	}
	return m.regs[address] or { 0 }
}

fn (mut m Model) peek_port(address u64, index int, offset u64) u32 {
	if !m.all_on() {
		// m1n1 looks at the link of each before it raises anything.
		if offset != 0x208 {
			m.wrong('a read of port ${index} without power')
		}
		return 0
	}
	if offset != 0x208 && !m.rc_runs() {
		m.wrong('a read of port ${index} before the root complex runs')
	}
	if index != 0 {
		if offset != 0x208 {
			m.wrong('a read of port ${index}, which is not ours')
		}
		return if m.other_link && index == 2 { u32(1) } else { u32(0) }
	}
	match offset {
		0x080 { return m.regs[address] }
		0x088 {
			return if m.turned_off != 0 && m.clock < m.turned_off { u32(0x11) } else { u32(0x10) }
		}
		0x0a8 {
			reset := m.regs[mw_port + 0x82c]
			mut value := if reset & 1 != 0 { u32(1) } else { u32(0) }
			if reset & (1 << 24) != 0 {
				value |= 0x10000
			}
			return value
		}
		0x100, 0x148, 0x210 { return 0 }
		0x208 {
			mut value := u32(0x1000)
			if m.up {
				value |= 1
			}
			if m.ready_at != 0 && m.clock < m.ready_at + 200 && m.clock >= m.ready_at {
				value |= 4
			}
			if m.l2 && m.clock >= m.turned_off {
				value |= 0x40
			}
			return value
		}
		0x804 {
			if m.stopped_at != 0 {
				return if m.clock >= m.stopped_at { u32(0) } else { u32(1) }
			}
			return if m.clocked() { u32(1) } else { u32(0) }
		}
		0x820 { return if m.l2 || !m.up { u32(4) } else { u32(0x00010001) } }
		else { return m.regs[address] or { 0 } }
	}
	return 0
}

fn (mut m Model) peek_root(address u64, offset u64) u32 {
	if !m.all_on() || !m.rc_runs() {
		m.wrong('a read of the root port without power, or before the root complex runs')
		return 0xffffffff
	}
	// Behind the selection the shadows do not read back through the same offsets.
	if offset in [u64(0x154), 0x178, 0x1ac, 0x8a8] {
		return 0x00300000
	}
	return m.regs[address] or { 0 }
}

fn (mut m Model) dart_answers() bool {
	if !m.clocked() || m.stopped_at != 0 {
		m.wrong('the DART of a port without its clock')
		return false
	}
	return true
}

fn (mut m Model) peek_dart(address u64, offset u64) u32 {
	if !m.dart_answers() {
		return 0xffffffff
	}
	if offset == 0x80 {
		return if m.clock < m.tlb_until { u32(1) << 31 } else { u32(0) }
	}
	return m.regs[address] or { 0 }
}

// ---------------------------------------------------------------- writes

fn model_write32(context voidptr, address u64, value u32) {
	mut m := model_of(context)
	m.write(address, 4, value)
}

fn model_write16(context voidptr, address u64, value u16) {
	mut m := model_of(context)
	m.write(address, 2, u32(value))
}

fn (mut m Model) write(address u64, width int, value u32) {
	m.clock++
	m.settle_down()
	word := address & ~u64(3)
	place, index, offset := place_of(word)
	if address & u64(width - 1) != 0 {
		m.wrong('a write of ${width} bytes at ${address:x}')
		return
	}
	old := m.regs[word] or { 0 }
	mut visible := old
	if place in [.lane, .phy, .root] {
		m.quiet = true
		visible = m.peek(word, place, index, offset)
		m.quiet = false
	}
	shift := 8 * (address & 2)
	m.trace << Access{
		place:  place
		index:  index
		offset: offset + (address & 3)
		width:  width
		value:  value
		old:    if width == 2 { (visible >> shift) & 0xffff } else { visible }
		at:     m.clock
	}
	if m.trace.len - 1 == m.ignore {
		return
	}
	mut next := value
	if width == 2 {
		// The other half of the word keeps what it has, status bits included.
		next = (old & ~(u32(0xffff) << shift)) | (value << shift)
	}
	if clear := m.one_bit[word] {
		next &= ~clear
	}
	m.poke(word, width, address & 3, place, index, offset, old, next)
	m.try_to_train()
}

fn (mut m Model) needs_power(place Where) {
	if !m.all_on() {
		m.wrong('a write of ${place} without power')
	}
}

fn (mut m Model) poke(word u64, width int, low u64, place Where, index int, offset u64, old u32, next u32) {
	if width == 2 && place !in [.root, .endpoint] {
		m.wrong('a write of 16 bits to ${place}')
	}
	match place {
		.nowhere { m.wrong('a write of ${word:x}, where nothing is') }
		.storage { m.wrong('a write to the SSD, ${offset:x}') }
		.power { m.wrong('a write to a power domain of the SSD') }
		.other_port { m.wrong('a write to port ${index}') }
		.top { m.wrong('a write to AUS5 top') }
		.bar {
			m.quiet = false
			m.peek(word, place, index, offset)
			m.regs[word] = next
		}
		.aon {
			m.needs_power(place)
			m.cold_only(place)
			if offset != 0x5c {
				m.wrong('a write to AUS5 aon ${offset:x}')
			}
			m.regs[word] = next
		}
		.axi2af {
			m.needs_power(place)
			m.cold_only(place)
			mut kept := next
			if offset <= 0x3c || (offset >= 0x410 && offset <= 0x440) {
				kept &= 0x7fffffff
			}
			if offset >= 0x310 && offset <= 0x340 {
				kept &= ~(u32(1) << 23)
			}
			m.regs[word] = kept
		}
		.phy {
			m.needs_power(place)
			m.cold_only(place)
			if offset == 0x4000 && (m.shared_phy == 0 || m.clock < m.shared_phy) {
				m.wrong('refclk is enabled before it is there')
			}
			if m.shared_phy == 0 {
				m.shared_phy = m.clock + 4000
			}
			m.regs[word] = next
		}
		.phy_ctl {
			m.needs_power(place)
			m.cold_only(place)
			match offset {
				0x00 {}
				0x04 {
					if next & 0x10 != 0 && old & 0x10 == 0 {
						m.status4 = m.clock + 200
					}
					if next & 0x20 == 0 && old & 0x20 != 0 {
						if m.status4 == 0 || m.clock < m.status4 {
							m.wrong('the PHY goes on before its first step is done')
						}
						m.status0 = m.clock + 200
					}
				}
				else { m.wrong('a write to PHY control ${offset:x}') }
			}
			m.regs[word] = next
		}
		.rc {
			m.needs_power(place)
			m.cold_only(place)
			if offset !in [u64(0x04), 0x50, 0x54] {
				m.wrong('a write to the root complex, ${offset:x}')
			}
			m.regs[word] = next
			if offset == 0x50 && next & 1 != 0 {
				if !m.has(mw_phy + 0x4000, 1) || !m.has(mw_phy_ctl, 1 << 27)
					|| m.regs[mw_rc + 0x54] != 0x140 || m.status0 == 0 {
					m.wrong('the root complex runs before its PHY')
				}
				m.rc_run = m.clock + 300
				if m.storage_after == 'shared' {
					m.regs[mw_sart + 0x64] = 0
				}
			}
		}
		.lane { m.poke_lane(word, offset, old, next) }
		.i2axi {
			m.needs_power(place)
			if offset != 0x80 {
				m.wrong('a write to the interrupt block, ${offset:x}')
			}
		}
		.perst { m.poke_perst(word, old, next) }
		.port { m.poke_port(word, offset, old, next) }
		.root { m.poke_root(word, width, low, offset, old, next) }
		.endpoint { m.poke_endpoint(word, width, low, index, offset, old, next) }
		.dart { m.poke_dart(word, offset, next) }
	}
}

// What all ports share is written only while none has a link and the port is not trained.
fn (mut m Model) cold_only(place Where) {
	if m.up || m.other_link || m.levels.len != 0 {
		m.wrong('a write of ${place} after the shared PHY was up')
	}
}

fn (mut m Model) poke_lane(word u64, offset u64, old u32, next u32) {
	m.needs_power(.lane)
	if offset != 0 {
		m.wrong('a write to the lane, ${offset:x}')
	}
	set := next & ~old
	cleared := old & ~next
	if m.up && !m.l2 {
		m.wrong('a write to the lane of a link that is up')
	}
	if set & 2 != 0 && old & 1 == 0 {
		m.wrong('the second clock of the lane before the first')
	}
	if cleared & 0x10 != 0 && next & 3 != 3 {
		m.wrong('the buffer of the lane before its clocks')
	}
	if set & 0x600 != 0 && (next & 0x13 != 3 || !m.clocked()) {
		m.wrong('the reference clock before the lane and the port are ready')
	}
	if set & 0x400 != 0 {
		if old & 0x200 == 0 {
			m.wrong('lane bit 10 before bit 9')
		}
		m.refclk_at = m.clock
	}
	if cleared & 0x400 != 0 {
		m.refclk_at = 0
	}
	if cleared & 0x600 != 0 && m.perst_up {
		m.wrong('the reference clock is taken from an endpoint that is not in reset')
	}
	m.regs[word] = next & ~u32(0xc)
}

fn (mut m Model) poke_perst(word u64, old u32, next u32) {
	if (old ^ next) & ~u32(0x27f) != 0 {
		m.wrong('bits of the pad that are not PERST#')
	}
	if next & 0x27e != 0x202 {
		m.wrong('the pad of PERST# is no output')
	}
	if next & 1 != 0 {
		if !m.released() {
			m.wrong('PERST# off while the SMC holds the N1')
		}
		if m.refclk_at == 0 || m.clock - m.refclk_at < 1000 {
			m.wrong('PERST# off before the reference clock has settled')
		}
		if m.has(mw_port + 0x80, 1) {
			m.wrong('PERST# off after training was started')
		}
		if !m.clocked() {
			m.wrong('PERST# off before the port is ready')
		}
		m.perst_up = true
		m.perst_at = m.clock
		// The rest of the port has to be as it will train.
		if m.regs[mw_ecam + 0x8bc] & 1 != 0 || m.regs[mw_ecam + 0xa0] & 0xf != 3
			|| (m.regs[mw_ecam + 0x710] >> 16) & 0x3f != 1
			|| (m.regs[mw_ecam + 0x80c] >> 8) & 0x1f != 1
			|| (m.regs[mw_ecam + 0x7c] >> 4) & 0x3f != 1
			|| m.regs[mw_ecam + 0x80c] & (1 << 17) == 0 {
			m.wrong('PERST# off before the root port is set up')
		}
	} else {
		if m.up && !m.l2 {
			m.wrong('PERST# on a link that is not in L2')
		}
		m.perst_up = false
		m.up = false
		m.training_at = 0
		if m.cycles == 0 && m.turned_off != 0 {
			m.cycling = true
			m.firmware = true
			m.identity = 0x1901106b
		}
		m.endpoint_defaults()
	}
	m.regs[word] = next
}

fn (mut m Model) poke_port(word u64, offset u64, old u32, next u32) {
	m.needs_power(.port)
	set := next & ~old
	match offset {
		0x080 {
			if set & 1 != 0 {
				if !m.perst_up {
					m.wrong('training is started with PERST# on')
				}
				if !m.clocked() || !m.has(mw_port + 0x800, 0x101) {
					m.wrong('training is started on a port that is not ready')
				}
			}
			m.regs[word] = next
		}
		0x088 {
			if next == 0x11 {
				if !m.up || m.regs[mw_ecam + 4] & 7 != 0 || m.bus_number() != 0 {
					m.wrong('PME_Turn_Off with the bridge open or without a link')
				}
				if m.regs[function_base(0) + 4] & 4 != 0 {
					m.wrong('PME_Turn_Off to an endpoint that may reach memory')
				}
				if !m.parking && m.regs[function_base(0) + 0x44] & 0x103 != 0x103 {
					m.wrong('PME_Turn_Off to an endpoint that is not in D3')
				}
				for function in 0 .. 3 {
					if m.parking && m.regs[function_base(function) + 4] & 4 != 0 {
						m.wrong('PME_Turn_Off while function ${function} may reach memory')
					}
					if m.parking && m.regs[function_base(function) + 0x50] & 0x10000 != 0 {
						m.wrong('PME_Turn_Off while function ${function} may send messages')
					}
				}
				if m.regs[mw_port + 0x800] & 0x100 == 0 {
					m.wrong('PME_Turn_Off with the clock gated')
				}
				m.turned_off = m.clock + 3000
				m.l2 = !m.never_l2
			} else if next != 0x110 {
				m.wrong('PME register ${next:x}')
			}
		}
		0x0a8, 0x208, 0x804, 0x820 { m.wrong('a write to the port, ${offset:x}') }
		0x100, 0x148, 0x210 {
			if next != 0xffffffff {
				m.wrong('part of status ${offset:x} is acknowledged')
			}
		}
		0x124 {
			if next & 1 != 0 {
				m.wrong('MSIs are enabled')
			}
			m.regs[word] = next
		}
		0x104 {
			if next != 0xffffffff {
				m.wrong('interrupts of the port are unmasked')
			}
			m.regs[word] = next
		}
		0x13c {
			m.regs[word] = next
		}
		0x800 {
			if set & 1 != 0 {
				if !m.has(mw_port + 0x82c, 0x10000) || m.reset_at == 0 {
					m.wrong('the clock of the port before its reset')
				}
				for tune in tune_config {
					if m.regs[mw_port + tune.offset] & tune.mask != tune.value {
						m.wrong('the clock of the port before its tunables')
						break
					}
				}
			}
			if old & 1 != 0 && next & 1 == 0 && offset == 0x800 {
				if m.up {
					m.wrong('the clock is taken from a port with a link')
				}
				m.stopped_at = m.clock + 100
				m.ready_at = 0
			}
			m.regs[word] = next
		}
		0x82c {
			m.regs[word] = next
			if next & 0x10001 == 1 && old & 0x10000 != 0 {
				if !m.has(mw_port + 0x800, 1) {
					m.wrong('the port leaves reset without its clock')
				}
				if !m.never_ready {
					m.ready_at = m.clock + 300
				}
				m.stopped_at = 0
			}
			if next == 0x10000 {
				m.reset_at = m.clock
				if m.up {
					m.wrong('a port with a link is reset')
				}
				if m.cycling {
					// What the reset leaves of the root port's own registers nobody says.
					m.root_defaults()
				}
				if !m.cycling && m.levels.len == 2 && m.clock - m.resets[1] < 150_000 {
					m.wrong('the reset table too soon after the N1 left reset')
				}
				if !m.released() {
					m.wrong('the reset table while the SMC holds the N1')
				}
			}
		}
		else {
			if offset >= 0x3000 && offset < 0x3100 {
				m.poke_route(word, int((offset - 0x3000) / 4), old, next)
			} else if offset >= 0x3800 && offset < 0x3c00 {
				if next != 0 {
					m.wrong('an MSI is mapped')
				}
				if !m.cycling {
					m.wrong('the MSI map of a port that was not in use')
				}
				m.regs[word] = next
			} else if offset in [u64(0x084), 0x16c, 0x808, 0x130, 0x140, 0x144, 0x21c, 0x834, 0x83c,
				0x8a8, 0x8ac] {
				if m.up {
					m.wrong('port register ${offset:x} with the link up')
				}
				m.regs[word] = next
			} else {
				m.wrong('a write to the port, ${offset:x}')
			}
		}
	}
}

fn (mut m Model) poke_route(word u64, slot int, old u32, next u32) {
	if next == 0 {
		if !m.cycling {
			m.wrong('the routes of a port that was not in use')
		}
		m.regs[word] = 0
		return
	}
	if slot < 1 || slot > 3 || next != u32(0x80000000) | (u32(slot) << 16) | 0x100 | u32(slot - 1) {
		m.wrong('route ${next:x} in slot ${slot}')
	}
	if m.cycling {
		if m.perst_up || !m.clocked() {
			m.wrong('a route comes back after PERST# is off, or before the port is ready')
		}
		if slot != 1 {
			m.wrong('a route that was not there comes back')
		}
	} else {
		if !m.up || m.clock < m.up_at + 100_000 {
			m.wrong('a route before there is a link')
		}
		if old & 0x80000000 != 0 {
			m.wrong('a route that is there is written again')
		}
		if slot != 1 && !m.firmware {
			m.wrong('a route of a function that is not there')
		}
	}
	m.regs[word] = next
}

fn (mut m Model) poke_root(word u64, width int, low u64, offset u64, old u32, next u32) {
	m.needs_power(.root)
	// Registers that share a word with status bits, which a write of all of it clears.
	narrow := offset in [u64(0x04), 0x1c, 0x3c, 0x80, 0x8c, 0x98, 0xa0]
	if narrow && width != 2 {
		m.wrong('a write of 32 bits to the root port, ${offset:x}')
	}
	if offset == 0x78 && width != 2 && m.regs[mw_ecam + 0x8bc] & 1 == 0 {
		m.wrong('a write of 32 bits to the device control of the root port')
	}
	if !narrow && offset != 0x78 && width != 4 {
		m.wrong('a write of 16 bits to the root port, ${offset:x}')
	}
	if width == 2 && low == 2 && offset != 0x3c {
		m.wrong('a write to a status of the root port, ${offset:x}')
	}
	unlocked := m.regs[mw_ecam + 0x8bc] & 1 != 0
	set := next & ~old
	match offset {
		0x04 {
			if next & 7 != 0 && next & 7 != 6 {
				m.wrong('command ${next & 0xffff:x} of the root port')
			}
			if next & 6 != 0 {
				if !m.up {
					m.wrong('the bridge is opened without a link')
				}
				if m.regs[mw_ecam + 0x20] & 0xfff0fff0 != 0x89f08600
					|| m.regs[mw_ecam + 0x24] & 0xfff0fff0 != 0x85f08200
					|| m.regs[mw_ecam + 0x28] != 0 || m.regs[mw_ecam + 0x2c] != 0 {
					m.wrong('the bridge is opened before its windows')
				}
				if next & 0x400 == 0 {
					m.wrong('the root port may interrupt')
				}
				if m.bus_number() != 1 {
					m.wrong('the bridge is opened before its bus has a number')
				}
			}
		}
		0x18 {
			number := (next >> 8) & 0xff
			if next & 0xff != 0 || (next >> 16) & 0xff != number || number > 1
				|| next >> 24 != old >> 24 {
				m.wrong('bus numbers ${next:x}')
			}
			if number == 1 && !m.up {
				m.wrong('the bus has a number before the link is there')
			}
		}
		0x20, 0x24, 0x28, 0x2c {
			if m.regs[mw_ecam + 4] & 6 != 0 {
				m.wrong('a window of an open bridge is moved')
			}
		}
		0x3c {
			if (next >> 16) & 0x40 != 0 || low != 2 {
				m.wrong('bridge control ${next:x}')
			}
		}
		0x80 {
			if next & 3 != 0 || next & 0x120 != 0 {
				m.wrong('link control ${next & 0xffff:x} of the root port')
			}
		}
		0x78, 0x8c, 0x98, 0xa0 {}
		0x7c, 0x194, 0x710, 0x154, 0x178, 0x1ac, 0x8a8, 0x890, 0xb80, 0xb88 {
			if !unlocked {
				m.wrong('a register of the root port, ${offset:x}, that is locked')
			}
			if m.up {
				m.wrong('a register of the root port, ${offset:x}, with a link')
			}
		}
		0x80c {
			if m.up {
				m.wrong('a register of the root port, ${offset:x}, with a link')
			}
			if set & (1 << 17) != 0 && unlocked {
				m.wrong('the speed is changed with the registers still open')
			}
		}
		0x8bc {
			if m.up || (m.ready_at == 0 || m.clock < m.ready_at) {
				m.wrong('the registers of the root port are opened with a link, or too early')
			}
		}
		else { m.wrong('a write to the root port, ${offset:x}') }
	}
	mut kept := next
	if offset == 0x20 || offset == 0x24 {
		// The kinds of the windows cannot be written, nor status beside them.
		kept = (next & 0xfff0fff0) | (old & 0x000f000f)
	}
	if offset == 0x80 || offset == 0x78 || offset == 0x8c {
		kept = (next & 0xffff) | (old & 0xffff0000)
	}
	m.regs[word] = kept
}

fn (mut m Model) bar_mask(function int, bar int) u32 {
	kind := if m.plain {
		u32(0)
	} else if m.wide {
		u32(0xc)
	} else {
		u32(8)
	}
	if bar == 0 {
		return 0xffff0000 | kind
	}
	if function == 0 && bar == 4 {
		return 0xfe000000 | kind
	}
	if kind & 4 != 0 && (bar == 1 || (function == 0 && bar == 5)) {
		return 0xffffffff
	}
	return 0
}

fn (mut m Model) bar_kind(function int, bar int) u32 {
	mask := m.bar_mask(function, bar)
	return if mask == 0 || mask == 0xffffffff { u32(0) } else { mask & 0xf }
}

fn (mut m Model) poke_endpoint(word u64, width int, low u64, function int, offset u64, old u32, next u32) {
	if !m.endpoint_answers(function) {
		m.wrong('a write to function ${function}, which is not there')
		return
	}
	narrow := offset in [u64(0x04), 0x44, 0x50, 0x5c, 0x78, 0x80, 0x98, 0xa0]
	if narrow && (width != 2 || low != if offset == 0x50 { 2 } else { 0 }) {
		m.wrong('a write of ${width} bytes to function ${function}, ${offset + low:x}')
	}
	if !narrow && width != 4 {
		m.wrong('a write of 16 bits to function ${function}, ${offset:x}')
	}
	match offset {
		0x04 {
			m.command(function, old, next)
		}
		0x10, 0x14, 0x18, 0x1c, 0x20, 0x24 {
			if m.regs[function_base(function) + 4] & 2 != 0 {
				m.wrong('a BAR of function ${function} is moved while it answers')
			}
			bar := int((offset - 0x10) / 4)
			mask := m.bar_mask(function, bar)
			m.regs[word] = (next & mask & ~u32(0xf)) | if mask == 0xffffffff {
				next & 0xf
			} else {
				m.bar_kind(function, bar)
			}
			return
		}
		0x44 {
			// D0, or D3 with PME once the endpoint is quiet.
			if next & 3 == 3 && m.regs[function_base(function) + 4] & 4 != 0 {
				m.wrong('D3 of a function that reaches memory')
			}
			if next & 3 != 0 && next & 3 != 3 {
				m.wrong('power state ${next & 3}')
			}
			if next & 3 == 3 && (next & 0x100 == 0 || m.pending[function] > 0) {
				m.wrong('D3 without PME, or before the function has drained')
			}
		}
		0x78, 0x98, 0xa0 {}
		0x80 {
			if next & 0x103 != 0 {
				m.wrong('link control ${next & 0xffff:x} of function ${function}')
			}
		}
		0x50 {
			// Only whether, and how many of those that are offered.
			m.regs[word] = (old & ~u32(0x00710000)) | (next & 0x00710000)
			if next & ~u32(0x00710000) != old & ~u32(0x00710000) {
				m.wrong('message flags ${next >> 16:x} of function ${function}')
			}
			if next & 0x10000 != 0 {
				m.messages_on(function, old, next)
				m.told_after_cycle = m.told_after_cycle || m.cycles == 1
			}
			return
		}
		0x54, 0x58, 0x5c {
			// Where they go does not change under a function that may send them.
			if m.regs[function_base(function) + 0x50] & 0x10000 != 0 && next != old {
				m.wrong('messages of function ${function} are moved while they are on')
			}
		}
		0xf88, 0xf8c, 0xf90 {}
		else { m.wrong('a write to function ${function}, ${offset:x}') }
	}
	m.regs[word] = next
}

fn (mut m Model) signals(function int) bool {
	return m.regs[function_base(function) + 0x50] & 0x10000 != 0
}

// Messages are turned on: where to, with which data, and how many.
fn (mut m Model) messages_on(function int, old u32, next u32) {
	base := function_base(function)
	address := u64(m.regs[base + 0x54]) | u64(m.regs[base + 0x58]) << 32
	if m.doorbell_takes(address) {
		m.wrong('messages of function ${function} to the doorbell, ${address:x}')
	}
	// Seen by the DART already: not in the tables only.
	if m.published != m.digest() || m.walk(function + 1, address) != mw_messages +
		u64(function) * 0x4000 {
		m.wrong('messages of function ${function} to ${address:x}, which is not its page')
	}
	if m.regs[base + 0x5c] != u32(0xa5a0) + 0x100 * u32(function) {
		m.wrong('messages of function ${function} with data ${m.regs[base + 0x5c]:x}')
	}
	if next & 0x00800000 == 0 {
		m.wrong('messages of function ${function}, which cannot address them')
	}
	count := (next >> 20) & 7
	if count > (next >> 17) & 7 || (count != 0 && count != 5) || (count == 5 && !m.firmware) {
		m.wrong('function ${function} may send ${1 << count} messages')
	}
	if m.regs[mw_port + 0x124] & 1 != 0 || m.regs[mw_port + 0x16c] or { 0 } != 0 {
		m.wrong('messages while the port takes some itself')
	}
	if m.regs[base + 4] & 4 != 0 && old & 0x10000 == 0 && m.cycles == 0 {
		m.wrong('function ${function} reached memory before it had its messages')
	}
}

// What a write of a message must never hit: where the port is told to take them, be it
// on or off, and where macOS and Linux tell it to.
fn (mut m Model) doorbell_takes(address u64) bool {
	port := u64(m.regs[mw_port + 0x16c] or { 0 }) | u64(m.regs[mw_port + 0x170] or { 0 }) << 32
	return address & ~u64(0xfff) == port & ~u64(0xfff) || address & ~u64(0xfff) == mw_doorbell
		|| (address >= mw_window_bus && address < mw_window_bus + mw_window_size)
}

// A function signals: a write of 32 bits by its requester ID, through the route to its
// stream and the stream's tables. Whether it arrived.
fn (mut m Model) send(function int, number u32) bool {
	base := function_base(function)
	if !m.up || m.regs[base + 4] & 4 == 0 || !m.signals(function) {
		return false
	}
	if m.regs[mw_ecam + 4] & 4 == 0 {
		m.wrong('a message of function ${function} behind a bridge that is closed')
		return false
	}
	address := u64(m.regs[base + 0x54]) | u64(m.regs[base + 0x58]) << 32
	if m.doorbell_takes(address) {
		m.wrong('a message of function ${function} rings the doorbell')
		return false
	}
	route := m.regs[mw_port + 0x3004 + u64(4 * function)] or { 0 }
	if route & 0x8000ffff != u32(0x80000100) | u32(function) {
		m.wrong('a message of function ${function} without a route')
		return false
	}
	physical := m.walk(int((route >> 16) & 0xff), address)
	if physical != mw_messages + u64(function) * 0x4000 {
		m.wrong('a message of function ${function} ends at ${physical:x}')
		return false
	}
	count := u32(1) << ((m.regs[base + 0x50] >> 20) & 7)
	data := (m.regs[base + 0x5c] & 0xffff & ~(count - 1)) | (number & (count - 1))
	unsafe {
		*(&u32(u64(m.message_memory) + (physical - mw_messages))) = data
	}
	m.arrived << [u32(function), data]
	return true
}

struct Span {
	first u64
	end   u64
	fn_   int
}

fn (mut m Model) spans() []Span {
	mut found := []Span{}
	for function in 0 .. 3 {
		for bar in [0, 4] {
			mask := m.bar_mask(function, bar)
			if mask == 0 || mask == 0xffffffff {
				continue
			}
			size := u64(~(mask & 0xfffffff0)) + 1
			start := u64(m.regs[function_base(function) + 0x10 + u64(4 * bar)] & 0xfffffff0)
			if start != 0 {
				found << Span{start, start + (size & 0xffffffff), function}
			}
		}
	}
	return found
}

fn (mut m Model) command(function int, old u32, next u32) {
	base := function_base(function)
	if next & 1 != 0 {
		m.wrong('function ${function} answers I/O')
	}
	if next & 0x400 == 0 && next & 7 != 0 {
		m.wrong('function ${function} may interrupt')
	}
	set := next & ~old
	if set & 2 != 0 {
		for bar in [0, 4] {
			mask := m.bar_mask(function, bar)
			if mask == 0 {
				continue
			}
			size := (u64(~(mask & 0xfffffff0)) + 1) & 0xffffffff
			start := u64(m.regs[base + 0x10 + u64(4 * bar)] & 0xfffffff0)
			high := if mask & 4 != 0 { m.regs[base + 0x14 + u64(4 * bar)] } else { u32(0) }
			frame := if mask & 8 != 0 { mw_ecam + 0x24 } else { mw_ecam + 0x20 }
			first := u64(m.regs[frame] & 0xfff0) << 16
			end := u64(m.regs[frame] & 0xfff00000) + 0x100000
			if start == 0 || start & (size - 1) != 0 || high != 0 || start < first || start + size > end
				|| start < mw_window_bus || start + size > mw_window_bus + mw_window_size {
				m.wrong('BAR ${bar} of function ${function} at ${start:x}, behind ${first:x} to ${end:x}')
			}
		}
		all := m.spans()
		for i in 0 .. all.len {
			for j in i + 1 .. all.len {
				if all[i].first < all[j].end && all[j].first < all[i].end {
					m.wrong('BARs of functions ${all[i].fn_} and ${all[j].fn_} overlap')
				}
			}
		}
		if m.regs[mw_ecam + 4] & 2 == 0 {
			m.wrong('function ${function} answers behind a bridge that does not')
		}
	}
	if set & 4 != 0 {
		stream := u32(function) + 1
		route := m.regs[mw_port + 0x3000 + u64(4 * stream)] or { 0 }
		if route != u32(0x80000000) | (stream << 16) | 0x100 | u32(function) {
			m.wrong('function ${function} reaches memory before it is routed')
		}
		if !m.translates(int(stream)) {
			m.wrong('function ${function} reaches memory before its stream translates')
		}
		if m.regs[mw_ecam + 4] & 4 == 0 {
			m.wrong('function ${function} reaches memory behind a bridge that does not')
		}
		// In the cycle Linux restores the command first.
		if !m.signals(function) && !(function == 0 && m.cycles == 1 && !m.told_after_cycle) {
			m.wrong('function ${function} reaches memory before it has its messages')
		}
		if next & 2 == 0 {
			m.wrong('function ${function} reaches memory before it answers')
		}
		if m.regs[base + 0x44] & 3 != 0 && m.cycles == 0 {
			m.wrong('function ${function} reaches memory asleep')
		}
	}
}

fn (mut m Model) translates(stream int) bool {
	tcr := m.regs[mw_dart + 0x1000 + u64(4 * stream)] or { 0 }
	ttbr := m.regs[mw_dart + 0x1400 + u64(4 * stream)] or { 0 }
	return tcr & 1 != 0 && tcr & 0x86 == 0 && ttbr & 1 != 0
		&& m.regs[mw_dart + 0xc00] or { 0 } & (u32(1) << stream) != 0
}

fn (mut m Model) poke_dart(word u64, offset u64, next u32) {
	if !m.dart_answers() {
		return
	}
	match offset {
		0x80 {
			if m.clock < m.tlb_until {
				m.wrong('a command to a DART that is busy')
			}
			if m.published != m.digest() {
				m.wrong('a flush before the tables are seen')
			}
			op := (next >> 8) & 7
			stream := next & 0xff
			if op == 4 {
				if m.regs[mw_dart + 0x210] & 2 == 0 {
					m.wrong('a DART that is not locked is unlocked')
				}
			} else if op == 1 {
				v2 := m.regs[mw_dart + 8] & 0xffff >= 0x202
				if (next & 0x8000 != 0) != v2 || next & 0x6000 != 0 || stream >= m.streams() {
					m.wrong('flush ${next:x}')
				}
				m.flushed << stream
			} else {
				m.wrong('command ${next:x} to the DART')
			}
			m.tlb_until = m.clock + 6
		}
		0x104 {
			if next != 0 {
				m.wrong('errors of the DART are masked')
			}
			m.regs[word] = next
		}
		0xc00 {
			m.regs[word] = (m.regs[word] or { 0 }) | next
		}
		0x4000 {
			m.regs[word] = (m.regs[word] or { 0 }) & ~next
		}
		else {
			if offset >= 0x1000 && offset < 0x1000 + 4 * u64(m.streams()) {
				if next != 0 && next != 9 && next != 1 {
					m.wrong('control ${next:x} of a stream')
				}
				if next != 0 {
					stream := int((offset - 0x1000) / 4)
					if stream < 1 || stream > 3 || m.regs[mw_dart + 0x1400 + u64(4 * stream)] & 1 == 0 {
						m.wrong('stream ${stream} translates, with what?')
					}
					four := (m.regs[mw_dart + 8] >> 16) & 0x3f > 36
					if (next & 8 != 0) != four {
						m.wrong('the levels of stream ${stream}')
					}
				}
				m.regs[word] = next
			} else if offset >= 0x1400 && offset < 0x1400 + 4 * u64(m.streams()) {
				if next != 0 && m.published != m.digest() {
					m.wrong('a root before it is seen')
				}
				m.regs[word] = next
			} else {
				m.wrong('a write to the DART, ${offset:x}')
			}
		}
	}
}

fn (mut m Model) streams() u32 {
	return m.regs[mw_dart + 0x0c] & 0x1ff
}

// ---------------------------------------------------------------- what a test asks for

// The DART's own walk: the root of the stream, 11 bits a level above 16 KiB pages, the
// address of the next in bits 10 to 37 of an entry and 4 to the left of where it belongs.
fn (mut m Model) walk(stream int, address u64) u64 {
	if !m.translates(stream) {
		return 0
	}
	four := m.regs[mw_dart + 0x1000 + u64(4 * stream)] & 8 != 0
	if address >> (if four { 47 } else { 36 }) != 0 {
		return 0
	}
	mut table := u64(m.regs[mw_dart + 0x1400 + u64(4 * stream)] & 0x3ffffffc) << 12
	mut shifts := if four { [36, 25, 14] } else { [25, 14] }
	for level, shift in shifts {
		if table < mw_tables || table >= mw_tables + mw_table_pages * 0x4000 || table & 0x3fff != 0 {
			m.wrong('a walk leaves the tables, for ${address:x}')
			return 0
		}
		index := (address >> shift) & 0x7ff
		entry := unsafe { (&u64(m.table_memory))[(table - mw_tables) / 8 + index] }
		if entry & 1 == 0 {
			return 0
		}
		next := (entry & 0x3ffffffc00) << 4
		if level == shifts.len - 1 {
			// All of the page, for reading and writing, cached.
			if entry & 0xe != 0 || entry >> 52 != 0 || (entry >> 40) & 0xfff != 0xfff {
				m.wrong('entry ${entry:x} of ${address:x}')
			}
			return next | (address & 0x3fff)
		}
		if entry >> 38 != 0 || entry & 0x3fe != 0 {
			m.wrong('table entry ${entry:x} of ${address:x}')
		}
		table = next
	}
	return 0
}

fn (mut m Model) dma_off() bool {
	if m.regs[mw_ecam + 4] & 4 != 0 && m.cycles == 0 && m.up {
		return false
	}
	for function in 0 .. 3 {
		if m.regs[function_base(function) + 4] & 4 != 0 {
			return false
		}
	}
	return true
}

fn (m &Model) told() string {
	return m.violations.join('\n') + '\nstopped at ${m.port.stop.stage}: ${m.port.stop.what} ${m.port.stop.address:x} = ${m.port.stop.value:x}'
}
