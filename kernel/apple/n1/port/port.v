// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The PCIe port an M5 Pro's or Max's N1 (Wi-Fi and Bluetooth) is on: port 0 of apcie0
// in the T6050. iBoot leaves it without power, untrained and unrouted; whatever starts
// from iBoot without m1n1 has to do all of it. This is the part without a kernel: every
// register, delay and barrier goes through Hardware, every address and tunable through
// Board, so that tests/apple-n1/port can be the machine.
//
// What is done, and in which order, is from
//   m1n1   src/pcie_t6050.c (MIT): the power closure, the shared PHY and the bring-up
//          of one port, measured step by step on this SoC (the letters A to G are its),
//   Linux  drivers/pci/controller/pcie-apple.c (GPL-2.0): the routes, and the port reset
//          and training an N1 needs after its ROM has run (the asahi/omarchy branch),
//   Linux  centauri_pci.c, centauri_ipc.c (GPL-2.0-only): what is done to the N1's
//          functions around that reset,
//   Linux  apple-dart.c, io-pgtable-dart.c (GPL-2.0-only): the DART,
//   Linux  the T8142's centauri_pci.c and centauri_ipc.c (GPL-2.0-only): messages.
//
// Nothing is tidied up after a failure but DMA, which is off from then on: as in m1n1
// the first value that is not the expected one ends it, and a restart is the way back.
// The SSD hangs on the same controller. Its registers are read before the first write
// and compared after each step that touches anything shared.
module port

pub const gp_ports = 4
pub const functions = 3

// Power domains by the names of the pmgr's table. Those kept are on already or it is
// not for us to raise them; the others are raised in this order (m1n1, stage A).
pub const kept_domains = ['GPIO', 'APCIE_GP', 'FAB6_SOC', 'APHY_GP_AUS5_A']!
pub const raised_domains = ['APCIE_SYS_GP', 'APCIE_PHY_SW', 'APHY_GP_AUS5']!
// The SSD's, of which Board has the registers.
pub const storage_domains = ['APCIE_ST0', 'APCIE_ST1', 'FAB6_SOC', 'ANS', 'APCIE_SYS_ST0',
	'APCIE_SYS_ST1']!

pub struct Hardware {
pub mut:
	context voidptr
	read16  fn (voidptr, u64) u16  = unsafe { nil }
	read32  fn (voidptr, u64) u32  = unsafe { nil }
	write16 fn (voidptr, u64, u16) = unsafe { nil }
	write32 fn (voidptr, u64, u32) = unsafe { nil }
	// The first keeps the CPU, the second may give it to somebody else.
	delay_us fn (voidptr, u32) = unsafe { nil }
	sleep_ms fn (voidptr, u32) = unsafe { nil }
	now_us   fn (voidptr) u64  = unsafe { nil }
	// What memory was written is seen by the device before what is written next.
	barrier fn (voidptr) = unsafe { nil }
	// Raise the parents of what is on already, for the domain of that name; whether it
	// is on (1, 0, or less when there is none); raise it, and leave automatic power
	// management off.
	domain_settle fn (voidptr, string) bool = unsafe { nil }
	domain_on     fn (voidptr, string) int  = unsafe { nil }
	domain_raise  fn (voidptr, string) bool = unsafe { nil }
	// The SMC's pin that holds the N1 in reset at level 0 (function-reset).
	endpoint_reset fn (voidptr, u32) bool = unsafe { nil }
	// Where the registers at this CPU address are read and written, or 0.
	map_registers fn (voidptr, u64, u64) u64 = unsafe { nil }
}

// Apple's own list of registers to change: offset, size (32 bits each), mask and value
// (64 bits each), little endian.
pub struct Tunables {
pub:
	data   &u8 = unsafe { nil }
	length u32
}

// Where everything is, as Hardware takes addresses, and how long things take.
pub struct Board {
pub mut:
	ecam        u64
	rc          u64
	phy         u64
	phy_span    u64
	phy_ctl     u64
	axi2af      u64
	axi2af_span u64
	aus5_top    u64
	aus5_aon    u64
	// The control blocks of all four general-purpose ports, for the link checks.
	ports     [4]u64
	port_span u64
	lane      u64
	i2axi     u64
	perst     u64
	dart      u64
	dart_span u64
	// The part of the bus's addresses below 4 GiB that the CPU reaches, and where.
	window_bus  u64
	window_cpu  u64
	window_size u64
	// Memory for the DART's tables: zero, aligned to 16 KiB, `tables_address` to the DART.
	tables         voidptr
	tables_address u64
	tables_size    u64
	// And for what the functions signal, 16 KiB each, likewise zero and aligned; and the
	// address the port itself would take messages at (the tree's msi-address).
	messages         voidptr
	messages_address u64
	doorbell         u64

	axi2af_tunables Tunables
	phy_tunables    Tunables
	config_tunables Tunables
	rc_tunables     Tunables
	gen3_tunables   Tunables
	gen4_tunables   Tunables
	gen5_tunables   Tunables

	storage_ans  u64
	storage_nvme u64
	storage_sart u64
	storage_ps   [6]u64

	refclk_to_perst_us u32
	// Each level of function-reset, and what the N1 gets after it (m1n1).
	reset_level_ms  u32 = 50
	reset_settle_ms u32 = 100
	// From the link up to the first access of configuration space.
	link_settle_ms  u32 = 100
	link_timeout_us u32 = 1000000
}

pub enum Stage {
	none
	board
	storage
	power
	shared
	reset
	enable
	configure
	link
	numbers
	adoption
	translation
	windows
	resources
	messages
	enumeration
	quiesce
	turn_off
	disable
	restore
	done
}

pub fn stage_name(stage Stage) string {
	return match stage {
		.none { 'nothing' }
		.board { 'what the tree says' }
		.storage { 'the storage check' }
		.power { 'power (A)' }
		.shared { 'the shared PHY (S)' }
		.reset { 'the reset table (B)' }
		.enable { 'the port (C)' }
		.configure { 'the root port (D)' }
		.link { 'the link (E)' }
		.numbers { 'bus numbers (F)' }
		.adoption { 'the handover checks (G)' }
		.translation { 'the DART' }
		.windows { 'the bridge' }
		.resources { 'the BARs' }
		.messages { 'the messages' }
		.enumeration { 'the functions' }
		.quiesce { 'quiescing the endpoint' }
		.turn_off { 'taking the link down' }
		.disable { 'stopping the port' }
		.restore { 'restoring configuration' }
		.done { 'done' }
	}
}

// Where it ended and over what: the register as Hardware was given it, what it read,
// and during which stage.
pub struct Stop {
pub mut:
	stage   Stage
	what    string
	address u64
	value   u32
}

pub struct Bar {
pub mut:
	size         u64
	bus          u64
	wide         bool
	prefetchable bool
}

pub struct Function {
pub mut:
	identity u32
	pcie     u32
	pm       u32
	msi      u32
	bars     [6]Bar
	// Where Hardware reads and writes BAR 0.
	registers u64
	// Told to the port, and to the DART.
	routed   bool
	attached bool
	// Its BARs are answered.
	decoding bool
	// It knows where its messages go, and how many (a power of two) it may send.
	signals       bool
	message_count u16
}

@[heap]
pub struct Port {
pub mut:
	hw    Hardware
	board Board
	stop  Stop
	stage Stage
	bus   u32
	// The root port's PCI Express capability.
	root_pcie u32
	function  [3]Function
	// The speed and the width the link came up with.
	link_speed u32
	link_width u32
	// Found trained and taken over.
	adopted bool
	opened  bool
	ready   bool
	// The bridge has been told to pass something.
	bridged bool
	// The functions behind the first are there.
	enumerated bool
mut:
	// m1n1 reads back what it writes while it brings the port up, Linux does not when it
	// trains it anew.
	strict        bool
	storage       [storage_count]u32
	memory_next   u64
	prefetch_next u64
	dart          Dart
	saved_root    [16]u32
	saved         [16]u32
	saved_pcie    [10]u16
}

fn (mut p Port) fail(what string, address u64, value u32) bool {
	if p.stop.what.len == 0 {
		p.stop.stage = p.stage
		p.stop.what = what
		p.stop.address = address
		p.stop.value = value
	}
	return false
}

@[inline]
fn (p &Port) read32(address u64) u32 {
	return p.hw.read32(p.hw.context, address)
}

@[inline]
fn (p &Port) write32(address u64, value u32) {
	p.hw.write32(p.hw.context, address, value)
}

@[inline]
fn (p &Port) read16(address u64) u16 {
	return p.hw.read16(p.hw.context, address)
}

@[inline]
fn (p &Port) write16(address u64, value u16) {
	p.hw.write16(p.hw.context, address, value)
}

@[inline]
fn (p &Port) delay_us(us u32) {
	p.hw.delay_us(p.hw.context, us)
}

@[inline]
fn (p &Port) sleep_ms(ms u32) {
	p.hw.sleep_ms(p.hw.context, ms)
}

// Wait until what `mask` leaves of a register is `want`, or is not. Short waits keep the
// CPU; one that has taken 2 ms gives it away in between.
fn (mut p Port) wait(what string, address u64, mask u32, want u32, equal bool, us u32) bool {
	start := p.hw.now_us(p.hw.context)
	for {
		value := p.read32(address)
		if (value & mask == want) == equal {
			return true
		}
		waited := p.hw.now_us(p.hw.context) - start
		if waited >= us {
			return p.fail(what, address, value)
		}
		if waited < 2000 {
			p.delay_us(10)
		} else {
			p.sleep_ms(1)
		}
	}
	return false
}

fn (mut p Port) wait_set(what string, address u64, bits u32, us u32) bool {
	return p.wait(what, address, bits, bits, true, us)
}

fn (mut p Port) wait_clear(what string, address u64, bits u32, us u32) bool {
	return p.wait(what, address, bits, 0, true, us)
}

// Clear and set bits. While bringing up, require exactly that of what is read back.
fn (mut p Port) change(what string, address u64, clear u32, set u32) bool {
	old := p.read32(address)
	p.write32(address, (old & ~clear) | set)
	if !p.strict {
		return true
	}
	value := p.read32(address)
	if value & (clear | set) != set {
		return p.fail(what, address, value)
	}
	return true
}

fn le32(data &u8) u32 {
	unsafe {
		return u32(data[0]) | u32(data[1]) << 8 | u32(data[2]) << 16 | u32(data[3]) << 24
	}
}

const tunable_bytes = u32(24)

// Only 32-bit records exist in these lists (m1n1, copy_port_tunables): anything else is
// refused, and before anything is written.
pub fn valid_tunables(list Tunables, span u64) bool {
	if list.data == unsafe { nil } || list.length == 0 || list.length % tunable_bytes != 0
		|| span < 4 {
		return false
	}
	for at := u32(0); at < list.length; at += tunable_bytes {
		record := unsafe { list.data + at }
		offset := le32(record)
		if unsafe { le32(record + 4) != 4 || le32(record + 12) != 0 || le32(record + 20) != 0 } {
			return false
		}
		if offset & 3 != 0 || u64(offset) > span - 4 {
			return false
		}
	}
	return true
}

fn (p &Port) apply(list Tunables, base u64) {
	for at := u32(0); at < list.length; at += tunable_bytes {
		record := unsafe { list.data + at }
		address := base + le32(record)
		mask := unsafe { le32(record + 8) }
		value := unsafe { le32(record + 16) }
		p.write32(address, (p.read32(address) & ~mask) | value)
	}
}

// AXI2AF records whose written bit reads back 0, as m1n1 found in every run: bit 31 at
// 0 to 0x3c and 0x410 to 0x440, bit 23 at 0x310 to 0x340.
fn axi2af_excused(offset u32) u32 {
	if offset <= 0x3c || (offset >= 0x410 && offset <= 0x440) {
		return u32(1) << 31
	}
	if offset >= 0x310 && offset <= 0x340 {
		return u32(1) << 23
	}
	return 0
}

// Every masked bit of a list must read back as it was written.
fn (mut p Port) check(what string, list Tunables, base u64, axi2af bool) bool {
	if !p.strict {
		return true
	}
	for at := u32(0); at < list.length; at += tunable_bytes {
		record := unsafe { list.data + at }
		offset := le32(record)
		mask := unsafe { le32(record + 8) }
		value := unsafe { le32(record + 16) }
		excused := if axi2af { axi2af_excused(offset) } else { u32(0) }
		got := p.read32(base + offset)
		if got & mask != value & mask & ~excused {
			return p.fail(what, base + offset, got)
		}
	}
	return true
}

// The SSD as it was found, read only (and never the payloads of its mailbox).
const storage_ans_control = 0
const storage_boot_status = 2
const storage_cc = 3
const storage_csts = 4
const storage_ps = 7
const storage_sart = storage_ps + 6
const sart_slots = 16
const storage_count = storage_sart + 3 * sart_slots
const nvme_boot_status_ok = u32(0xde71ce55)

fn (p &Port) storage_address(index int) u64 {
	b := unsafe { &p.board }
	return match index {
		0 { b.storage_ans + 0x44 }
		1 { b.storage_ans + 0x48 }
		2 { b.storage_nvme + 0x1300 }
		3 { b.storage_nvme + 0x14 }
		4 { b.storage_nvme + 0x1c }
		5 { b.storage_ans + 0x8110 }
		6 { b.storage_ans + 0x8114 }
		else {
			if index < storage_sart {
				b.storage_ps[index - storage_ps]
			} else {
				slot := (index - storage_sart) / 3
				kind := (index - storage_sart) % 3
				b.storage_sart + u64(0x60 * kind + 4 * slot)
			}
		}
	}
}

fn (mut p Port) storage_check(reference bool) bool {
	before := p.stage
	p.stage = .storage
	if !p.storage_unharmed(reference) {
		return false
	}
	p.stage = before
	return true
}

fn (mut p Port) storage_unharmed(reference bool) bool {
	for i in 0 .. storage_count {
		address := p.storage_address(i)
		value := p.read32(address)
		if reference {
			p.storage[i] = value
		}
		old := p.storage[i]
		if value != old && i >= storage_ps && i < storage_sart {
			// What a domain actually is and whether it was gated may move, the rest not.
			// One under automatic power management moves the state of that as well.
			mut may_move := u32(0x3f0)
			if old & value & (u32(1) << 28) != 0 {
				may_move |= 0x0f000000
			}
			if (value ^ old) & ~may_move != 0 {
				return p.fail('a power domain of the SSD changed', address, value)
			}
		} else if value != old
			&& (i >= storage_sart || i == storage_boot_status || i == storage_cc) {
			return p.fail('the SSD changed', address, value)
		}
		if i == storage_ans_control && value & 0x10 == 0 {
			return p.fail('the SSD controller does not run', address, value)
		}
		if i == storage_boot_status && value != nvme_boot_status_ok {
			return p.fail('the SSD is not up', address, value)
		}
		if i == storage_csts && value & 2 != 0 {
			return p.fail('the SSD reports a fatal error', address, value)
		}
	}
	return true
}

fn (mut p Port) tune(what string, list Tunables, base u64, axi2af bool) bool {
	p.apply(list, base)
	return p.check(what, list, base, axi2af)
}
