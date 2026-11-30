// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The PCIe port of the N1 on an M5 Pro or Max as the kernel has it: where iBoot's tree
// says everything is, the registers mapped, memory the N1 may reach, and apple/n1/port
// over it as the bus.Bus that apple/n1/radio asks for. What is looked for in the tree is
// what m1n1 src/pcie_t6050.c (MIT) looks for, find_regs(), find_port_regs() and
// storage_find(), and Linux's t6050-die0.dtsi and j716c.dts give the rest.
//
// Nothing here runs before open(), and that once. A machine whose tree is not this one
// is left alone, and the reason printed: on the first boots the console is all there is.
@[has_globals]
module board

import aarch64.cpu
import aarch64.kio
import aarch64.timer
import apple.n1.bus
import apple.n1.port
import apple.smc
import devcore
import devicetree
import klock
import memory

// The apcie0 node's registers: what the ports share, then six of each port.
const reg_ecam = 0
const reg_rc = 1
const reg_phy = 2
const reg_phy_ctl = 3
const reg_axi2af = 5
const reg_aus5_top = 10
const reg_aus5_aon = 11
const reg_port = 16
const regs_per_port = 6
const reg_count = reg_port + regs_per_port * port.gp_ports
const reg_port_lane = 2
const reg_port_i2axi = 3

// One secondary bus per root port, and the root bus.
const ecam_bytes = u64(port.gp_ports + 1) << 20
const function_gpio = u32(0x4750494f) // GPIO
const function_smc = u32(0x704b5734) // pKW4

struct Plan {
mut:
	ecam     devicetree.DTReg
	rc       devicetree.DTReg
	phy      devicetree.DTReg
	phy_ctl  devicetree.DTReg
	axi2af   devicetree.DTReg
	aus5_top devicetree.DTReg
	aus5_aon devicetree.DTReg
	ports    [4]devicetree.DTReg
	lane     devicetree.DTReg
	i2axi    devicetree.DTReg
	perst    u64
	dart     devicetree.DTReg
	// The 32-bit window of the bus.
	window_bus  u64
	window_cpu  u64
	window_size u64
	// Where the port takes messages if it is told to.
	doorbell u64

	axi2af_tunables port.Tunables
	phy_tunables    port.Tunables
	config_tunables port.Tunables
	rc_tunables     port.Tunables
	gen3_tunables   port.Tunables
	gen4_tunables   port.Tunables
	gen5_tunables   port.Tunables

	refclk_to_perst u32
	reset_key       u32
	reset_word      u32

	ans   devicetree.DTReg
	nvme  devicetree.DTReg
	sart  devicetree.DTReg
	power port.Pmgr
}

__global (
	n1_board_taken bool
	n1_board_port  = &port.Port(unsafe { nil })
	n1_board_plan  Plan
	n1_board_lock  klock.Lock
)

fn refuse(reason string) bool {
	C.kprintf(c'n1: device tree: %.*s\n', i32(reason.len), reason.str)
	return false
}

fn compatible(node &devicetree.DTNode, value string) bool {
	list := devicetree.get_string_list(node, 'compatible') or { return false }
	defer {
		unsafe { list.free() }
	}
	for item in list {
		if item == value {
			return true
		}
	}
	return false
}

fn usable(r devicetree.DTReg, minimum u64) bool {
	return r.base != 0 && r.base & 3 == 0 && r.size >= minimum && r.size <= 0x10000000
		&& r.base <= ~u64(0) - r.size
}

fn first_reg(path string, kind string, index int, minimum u64) ?devicetree.DTReg {
	node := devicetree.find_node(path)?
	if kind.len != 0 && !compatible(node, kind) {
		return none
	}
	regs := devicetree.get_translated_reg_ranges(node)?
	defer {
		unsafe { regs.free() }
	}
	if index >= regs.len || !usable(regs[index], minimum) {
		return none
	}
	return regs[index]
}

fn tunables(node &devicetree.DTNode, name string) port.Tunables {
	list := devicetree.get_property(node, name) or { return port.Tunables{} }
	return port.Tunables{
		data:   unsafe { &u8(list.data) }
		length: list.len
	}
}

// A word of a property that is made of them, as Apple writes them.
fn word(node &devicetree.DTNode, name string, index u32) ?u32 {
	property := devicetree.get_property(node, name)?
	if property.len < 4 * (index + 1) {
		return none
	}
	data := unsafe { &u8(property.data) + 4 * index }
	return unsafe { u32(data[0]) | u32(data[1]) << 8 | u32(data[2]) << 16 | u32(data[3]) << 24 }
}

fn is_function(node &devicetree.DTNode, name string, kind u32) bool {
	property := devicetree.get_property(node, name) or { return false }
	return property.len == 16 && word(node, name, 1) or { u32(0) } == kind
}

fn discover_host(node &devicetree.DTNode, mut plan Plan) bool {
	if !compatible(node, 'apcie,t6050') {
		return refuse('/arm-io/apcie0 is not the controller expected')
	}
	if word(node, 'lane-cfg', 0) or { u32(1) } != 0 {
		return refuse('lane-cfg is not 0')
	}
	regs := devicetree.get_translated_reg_ranges(node) or { return refuse('no registers of apcie0') }
	defer {
		unsafe { regs.free() }
	}
	if regs.len != reg_count {
		return refuse('apcie0 has another number of registers')
	}
	plan.ecam = regs[reg_ecam]
	plan.rc = regs[reg_rc]
	plan.phy = regs[reg_phy]
	plan.phy_ctl = regs[reg_phy_ctl]
	plan.axi2af = regs[reg_axi2af]
	plan.aus5_top = regs[reg_aus5_top]
	plan.aus5_aon = regs[reg_aus5_aon]
	for i in 0 .. port.gp_ports {
		plan.ports[i] = regs[reg_port + regs_per_port * i]
		if !usable(plan.ports[i], 0x20c) {
			return refuse('the registers of a port are not those expected')
		}
	}
	plan.lane = regs[reg_port + reg_port_lane]
	plan.i2axi = regs[reg_port + reg_port_i2axi]
	if !usable(plan.ecam, ecam_bytes) || !usable(plan.rc, 0x60) || !usable(plan.phy, 0x4004)
		|| !usable(plan.phy_ctl, 0xc) || !usable(plan.axi2af, 0x444)
		|| !usable(plan.aus5_top, 0x98) || !usable(plan.aus5_aon, 0x60)
		|| !usable(plan.ports[0], 0x3c00) || !usable(plan.lane, 4) || !usable(plan.i2axi, 0x88) {
		return refuse('the registers of apcie0 are not those expected')
	}
	plan.doorbell = devicetree.get_le_u64(node, 'msi-address') or {
		return refuse('apcie0 has no msi-address')
	}
	plan.axi2af_tunables = tunables(node, 'apcie-axi2af-tunables')
	plan.phy_tunables = tunables(node, 'apcie-phy-tunables')
	return discover_window(node, mut plan)
}

// The cells of `ranges` are big-endian here, and three of them make an address of the
// bus. The loader turns each value round as a whole, so that the cell which says what
// kind of address it is comes last of the three.
fn discover_window(node &devicetree.DTNode, mut plan Plan) bool {
	cells := devicetree.get_u32_array(node, 'ranges') or { return refuse('apcie0 has no ranges') }
	defer {
		unsafe { cells.free() }
	}
	if cells.len % 7 != 0 {
		return refuse('the ranges of apcie0 are not those expected')
	}
	for i := 0; i < cells.len; i += 7 {
		if cells[i + 2] >> 24 != 0x02 {
			continue
		}
		plan.window_bus = u64(cells[i]) << 32 | u64(cells[i + 1])
		plan.window_cpu = u64(cells[i + 3]) << 32 | u64(cells[i + 4])
		plan.window_size = u64(cells[i + 5]) << 32 | u64(cells[i + 6])
	}
	if plan.window_cpu == 0 || plan.window_bus + plan.window_size > u64(1) << 32 {
		return refuse('apcie0 has no window of 32-bit addresses')
	}
	return true
}

fn discover_port(node &devicetree.DTNode, mut plan Plan) bool {
	if !compatible(node, 'apcie-bridge') || word(node, 'apcie-port', 0) or { u32(1) } != 0 {
		return refuse('pci-bridge0 is not port 0')
	}
	devicetree.get_property(node, 'centauri-builtin') or {
		return refuse('no N1 behind pci-bridge0')
	}
	plan.refclk_to_perst = word(node, 't-refclk-to-perst', 0) or {
		return refuse('pci-bridge0 has no t-refclk-to-perst')
	}
	if plan.refclk_to_perst > 100000 {
		return refuse('t-refclk-to-perst is out of reason')
	}
	gpio := devicetree.find_node('/arm-io/gpio0') or { return refuse('no /arm-io/gpio0') }
	handle := word(gpio, 'AAPL,phandle', 0) or { return refuse('gpio0 has no phandle') }
	if !is_function(node, 'function-perst', function_gpio)
		|| word(node, 'function-perst', 0) or { u32(0) } != handle {
		return refuse('PERST# is not a pin of gpio0')
	}
	pin := word(node, 'function-perst', 2) or { return refuse('PERST# has no pin') }
	pads := first_reg('/arm-io/gpio0', '', 0, 4 * (u64(pin) + 1)) or {
		return refuse('the registers of gpio0 are not those expected')
	}
	plan.perst = pads.base + 4 * u64(pin)
	if !is_function(node, 'function-reset', function_smc) {
		return refuse('the reset of the N1 is not a pin of the SMC')
	}
	plan.reset_key = word(node, 'function-reset', 2) or { u32(0) }
	plan.reset_word = word(node, 'function-reset', 3) or { u32(0) }
	if plan.reset_key >> 24 != u32(`g`) || plan.reset_word & 0xffff != 0 {
		return refuse('the reset of the N1 is not a pin of the SMC')
	}
	plan.config_tunables = tunables(node, 'apcie-config-tunables')
	plan.rc_tunables = tunables(node, 'pcie-rc-tunables')
	plan.gen3_tunables = tunables(node, 'pcie-rc-gen3-shadow-tunables')
	plan.gen4_tunables = tunables(node, 'pcie-rc-gen4-shadow-tunables')
	plan.gen5_tunables = tunables(node, 'pcie-rc-gen5-shadow-tunables')
	return true
}

// The functions' mappers below the DART are of the streams 1, 2 and 3.
fn discover_dart(bridge &devicetree.DTNode, mut plan Plan) bool {
	plan.dart = first_reg('/arm-io/dart-apcie0', 'dart,t8110', 0, 0x1800) or {
		return refuse('no DART for port 0 that is known')
	}
	node := devicetree.find_node('/arm-io/dart-apcie0') or { return refuse('no dart-apcie0') }
	if word(node, 'page-size', 0) or { u32(0) } != u32(port.dma_page) {
		return refuse('dart-apcie0 has other pages')
	}
	mut found := 0
	for child in bridge.children {
		function := if child.name.starts_with('centauri-control') {
			bus.control
		} else if child.name.starts_with('centauri-alpha') {
			bus.alpha
		} else if child.name.starts_with('centauri-beta') {
			bus.beta
		} else {
			continue
		}
		handle := word(child, 'iommu-parent', 0) or { return refuse('a function has no mapper') }
		mapper := devicetree.find_phandle(handle) or { return refuse('a mapper is missing') }
		if mapper.parent != node || !compatible(mapper, 'iommu-mapper')
			|| word(mapper, 'reg', 0) or { u32(0) } != port.stream_of(function) {
			return refuse('the streams of the N1 are not 1, 2 and 3')
		}
		found++
	}
	if found != port.functions {
		return refuse('the N1 has not the three functions expected')
	}
	return true
}

fn discover_storage(mut plan Plan) bool {
	plan.ans = first_reg('/arm-io/ans', 'iop,ascwrap-v6', 0, 0x8118) or {
		return refuse('no /arm-io/ans')
	}
	plan.nvme = first_reg('/arm-io/ans', '', 9, 0x1304) or { return refuse('no NVMe of /arm-io/ans') }
	plan.sart = first_reg('/arm-io/sart-ans', '', 0, 0x100) or { return refuse('no /arm-io/sart-ans') }
	return true
}

fn discover_power(mut plan Plan) bool {
	node := devicetree.find_node('/arm-io/pmgr') or { return refuse('no /arm-io/pmgr') }
	if !compatible(node, 'pmgr1,t6050') {
		return refuse('/arm-io/pmgr is not the one expected')
	}
	domains := devicetree.get_property(node, 'devices') or { return refuse('the pmgr has no domains') }
	plan.power.devices = unsafe { &u8(domains.data) }
	plan.power.length = domains.len
	groups := devicetree.get_property(node, 'ps-groups') or {
		return refuse('the pmgr has no groups of registers')
	}
	regs := devicetree.get_translated_reg_ranges(node) or { return refuse('no registers of the pmgr') }
	defer {
		unsafe { regs.free() }
	}
	if groups.len == 0 || groups.len % 12 != 0 || groups.len / 12 > port.pmgr_groups {
		return refuse('the groups of the pmgr are not those expected')
	}
	for i in u32(0) .. groups.len / 12 {
		index := word(node, 'ps-groups', 3 * i) or { u32(0xffffffff) }
		offset := word(node, 'ps-groups', 3 * i + 1) or { u32(0) }
		if index >= u32(regs.len) || !usable(regs[index], u64(offset) + 4) {
			return refuse('the groups of the pmgr are not those expected')
		}
		plan.power.groups[i] = regs[index].base + offset
	}
	plan.power.group_count = groups.len / 12
	plan.power.read32 = n1_power_read32
	plan.power.write32 = n1_power_write32
	plan.power.delay_us = n1_delay_us
	if !plan.power.valid() {
		return refuse('the domains of the pmgr are of another kind')
	}
	for i in 0 .. port.storage_domains.len {
		if plan.power.register(plan.power.find(port.storage_domains[i])) == 0 {
			return refuse(port.storage_domains[i])
		}
	}
	for i in 0 .. port.kept_domains.len {
		if plan.power.register(plan.power.find(port.kept_domains[i])) == 0 {
			return refuse(port.kept_domains[i])
		}
	}
	for i in 0 .. port.raised_domains.len {
		if plan.power.register(plan.power.find(port.raised_domains[i])) == 0 {
			return refuse(port.raised_domains[i])
		}
	}
	return true
}

fn discover(mut plan Plan) bool {
	if !devicetree.is_available() || devicetree.adt_chip_id() != 0x6050 {
		return refuse('not an M5 Pro or Max started by iBoot')
	}
	host := devicetree.find_node('/arm-io/apcie0') or { return refuse('no /arm-io/apcie0') }
	bridge := devicetree.find_node('/arm-io/apcie0/pci-bridge0') or {
		return refuse('no pci-bridge0')
	}
	if !discover_host(host, mut plan) || !discover_port(bridge, mut plan) {
		return false
	}
	if !port.valid_tunables(plan.axi2af_tunables, plan.axi2af.size)
		|| !port.valid_tunables(plan.phy_tunables, plan.phy.size)
		|| !port.valid_tunables(plan.config_tunables, plan.ports[0].size)
		|| !port.valid_tunables(plan.rc_tunables, 0x1000)
		|| !port.valid_tunables(plan.gen3_tunables, 0x1000)
		|| !port.valid_tunables(plan.gen4_tunables, 0x1000)
		|| !port.valid_tunables(plan.gen5_tunables, 0x1000) {
		return refuse('a list of tunables is missing or out of its window')
	}
	return discover_dart(bridge, mut plan) && discover_storage(mut plan)
		&& discover_power(mut plan)
}

fn show(name &char, base u64, size u64) {
	C.kprintf(c'n1: %s 0x%llx, 0x%llx bytes\n', name, base, size)
}

// What the tree says, without touching any of it.
pub fn show_plan() bool {
	mut plan := unsafe { &n1_board_plan }
	if !discover(mut plan) {
		return false
	}
	show(c'configuration', plan.ecam.base, plan.ecam.size)
	show(c'root complex', plan.rc.base, plan.rc.size)
	show(c'PHY', plan.phy.base, plan.phy.size)
	show(c'PHY control', plan.phy_ctl.base, plan.phy_ctl.size)
	show(c'AXI2AF', plan.axi2af.base, plan.axi2af.size)
	show(c'AUS5 top', plan.aus5_top.base, plan.aus5_top.size)
	show(c'AUS5 aon', plan.aus5_aon.base, plan.aus5_aon.size)
	for i in 0 .. port.gp_ports {
		show(c'port', plan.ports[i].base, plan.ports[i].size)
	}
	show(c'lane', plan.lane.base, plan.lane.size)
	show(c'interrupts', plan.i2axi.base, plan.i2axi.size)
	show(c'PERST# pad', plan.perst, 4)
	show(c'DART', plan.dart.base, plan.dart.size)
	show(c'window', plan.window_cpu, plan.window_size)
	show(c'window on the bus', plan.window_bus, plan.window_size)
	show(c'doorbell', plan.doorbell, 4)
	show(c'ANS', plan.ans.base, plan.ans.size)
	show(c'NVMe', plan.nvme.base, plan.nvme.size)
	show(c'SART', plan.sart.base, plan.sart.size)
	C.kprintf(c'n1: tunables %u %u %u %u %u %u %u bytes, refclk to PERST# %u us\n',
		plan.axi2af_tunables.length, plan.phy_tunables.length, plan.config_tunables.length,
		plan.rc_tunables.length, plan.gen3_tunables.length, plan.gen4_tunables.length,
		plan.gen5_tunables.length, plan.refclk_to_perst)
	C.kprintf(c'n1: reset by SMC key 0x%llx, word 0x%llx\n', u64(plan.reset_key), u64(plan.reset_word))
	for i in 0 .. port.kept_domains.len {
		show_domain(plan, port.kept_domains[i])
	}
	for i in 0 .. port.raised_domains.len {
		show_domain(plan, port.raised_domains[i])
	}
	for i in 0 .. port.storage_domains.len {
		show_domain(plan, port.storage_domains[i])
	}
	return true
}

fn show_domain(plan &Plan, name string) {
	C.kprintf(c'n1: domain %.*s at 0x%llx\n', i32(name.len), name.str,
		plan.power.register(plan.power.find(name)))
}

// What is handed over as a value has a name of its own: V may take another module's
// function of the same name instead.
fn n1_power_read32(_context voidptr, address u64) u32 {
	return kio.mmin32(unsafe { &u32(memory.map_mmio(address, 4)) })
}

fn n1_power_write32(_context voidptr, address u64, value u32) {
	kio.mmout32(unsafe { &u32(memory.map_mmio(address, 4)) }, value)
}

fn n1_read16(_context voidptr, address u64) u16 {
	return kio.mmin[u16](unsafe { &u16(address) })
}

fn n1_read32(_context voidptr, address u64) u32 {
	return kio.mmin32(unsafe { &u32(address) })
}

fn n1_write16(_context voidptr, address u64, value u16) {
	kio.mmout[u16](unsafe { &u16(address) }, value)
}

fn n1_write32(_context voidptr, address u64, value u32) {
	kio.mmout32(unsafe { &u32(address) }, value)
}

fn n1_delay_us(_context voidptr, us u32) {
	timer.busywait_us(u64(us))
}

fn n1_sleep_ms(_context voidptr, ms u32) {
	devcore.sleep_ms(u64(ms))
}

fn n1_now_us(_context voidptr) u64 {
	return timer.get_us()
}

fn n1_memory_barrier(_context voidptr) {
	cpu.dsb_sy()
}

fn n1_domain_settle(_context voidptr, name string) bool {
	return n1_board_plan.power.settle(name)
}

fn n1_domain_on(_context voidptr, name string) int {
	return n1_board_plan.power.is_on(name)
}

fn n1_domain_raise(_context voidptr, name string) bool {
	return n1_board_plan.power.raise(name)
}

fn n1_endpoint_reset(_context voidptr, level u32) bool {
	result := smc.write_pin(n1_board_plan.reset_key, n1_board_plan.reset_word | level)
	if result != 0 {
		C.kprintf(c'n1: the SMC refuses the reset pin: errno %d\n', i32(result))
		return false
	}
	return true
}

fn n1_map_bar(_context voidptr, address u64, size u64) u64 {
	return memory.map_mmio(address, size)
}

// Memory for tables and messages first: without it nothing is touched.
fn fill(mut p port.Port, plan &Plan) bool {
	pages := u64(port.table_pages)
	tables := u64(memory.pmm_alloc_aligned_fallible(pages * port.dma_page / memory.page_size,
		port.dma_page / memory.page_size))
	if tables == 0 {
		println('n1: no memory for the tables of the DART')
		return false
	}
	message_bytes := port.message_end - port.message_first
	messages := u64(memory.pmm_alloc_aligned_fallible(message_bytes / memory.page_size,
		port.dma_page / memory.page_size))
	if messages == 0 {
		memory.pmm_free(voidptr(tables), pages * port.dma_page / memory.page_size)
		println('n1: no memory for messages')
		return false
	}
	p.hw = port.Hardware{
		read16:         n1_read16
		read32:         n1_read32
		write16:        n1_write16
		write32:        n1_write32
		delay_us:       n1_delay_us
		sleep_ms:       n1_sleep_ms
		now_us:         n1_now_us
		barrier:        n1_memory_barrier
		domain_settle:  n1_domain_settle
		domain_on:      n1_domain_on
		domain_raise:   n1_domain_raise
		endpoint_reset: n1_endpoint_reset
		map_registers:  n1_map_bar
	}
	mut b := unsafe { &p.board }
	b.ecam = memory.map_mmio(plan.ecam.base, ecam_bytes)
	b.rc = memory.map_mmio(plan.rc.base, plan.rc.size)
	b.phy_span = plan.phy.size
	b.phy = memory.map_mmio(plan.phy.base, b.phy_span)
	b.phy_ctl = memory.map_mmio(plan.phy_ctl.base, 0x10)
	b.axi2af_span = plan.axi2af.size
	b.axi2af = memory.map_mmio(plan.axi2af.base, b.axi2af_span)
	b.aus5_top = memory.map_mmio(plan.aus5_top.base, 0x98)
	b.aus5_aon = memory.map_mmio(plan.aus5_aon.base, 0x60)
	for i in 0 .. port.gp_ports {
		b.ports[i] = memory.map_mmio(plan.ports[i].base, plan.ports[i].size)
	}
	b.port_span = plan.ports[0].size
	b.lane = memory.map_mmio(plan.lane.base, plan.lane.size)
	b.i2axi = memory.map_mmio(plan.i2axi.base, plan.i2axi.size)
	b.perst = memory.map_mmio(plan.perst, 4)
	b.dart_span = plan.dart.size
	b.dart = memory.map_mmio(plan.dart.base, plan.dart.size)
	b.window_bus = plan.window_bus
	b.window_cpu = plan.window_cpu
	b.window_size = plan.window_size
	b.tables = voidptr(tables + memory.get_hhdm_offset())
	b.tables_address = tables
	b.tables_size = pages * port.dma_page
	b.messages = voidptr(messages + memory.get_hhdm_offset())
	b.messages_address = messages
	b.doorbell = plan.doorbell
	b.axi2af_tunables = plan.axi2af_tunables
	b.phy_tunables = plan.phy_tunables
	b.config_tunables = plan.config_tunables
	b.rc_tunables = plan.rc_tunables
	b.gen3_tunables = plan.gen3_tunables
	b.gen4_tunables = plan.gen4_tunables
	b.gen5_tunables = plan.gen5_tunables
	b.storage_ans = memory.map_mmio(plan.ans.base, 0x8118)
	b.storage_nvme = memory.map_mmio(plan.nvme.base, 0x1304)
	b.storage_sart = memory.map_mmio(plan.sart.base, 0x100)
	for i in 0 .. port.storage_domains.len {
		b.storage_ps[i] = memory.map_mmio(plan.power.register(plan.power.find(port.storage_domains[i])),
			4)
	}
	b.refclk_to_perst_us = plan.refclk_to_perst
	return true
}

// Find the port, bring it up and give out the N1's first function. May sleep, for about
// half a second if all goes well. Once: the second call finds nothing.
pub fn open() ?&bus.Bus {
	if n1_board_taken {
		return none
	}
	n1_board_taken = true
	mut plan := unsafe { &n1_board_plan }
	if !discover(mut plan) {
		println('n1: invalid or unsupported device-tree resources; not probing')
		return none
	}
	mut p := &port.Port{}
	if !fill(mut p, plan) {
		unsafe { free(p) }
		return none
	}
	n1_board_port = p
	if !p.open() {
		report()
		return none
	}
	how := if p.adopted { c'found up' } else { c'up' }
	C.kprintf(c'n1: port 0 %s, Gen%d x%d, 0x%llx, DART version 0x%llx with %d levels\n', how,
		i32(p.link_speed), i32(p.link_width), u64(p.function[0].identity), u64(p.dart_version()),
		i32(p.dart_levels()))
	return &bus.Bus{
		context:        voidptr(p)
		config_read32:  n1_config_read32
		config_write32: n1_config_write32
		read32:         n1_register_read32
		write32:        n1_register_write32
		allocate:       n1_allocate
		master:         n1_master
		cycle:          n1_cycle
		enumerate:      n1_enumerate
		barrier:        n1_memory_barrier
		now_us:         n1_now_us
		wait_us:        n1_wait_us
	}
}

// Where the port stopped, what the functions signalled last and what the DART refused.
pub fn report() {
	p := n1_board_port
	if p == unsafe { nil } {
		return
	}
	if p.stop.what.len != 0 {
		stage := port.stage_name(p.stop.stage)
		mut address := p.stop.address
		if address >= memory.get_hhdm_offset() {
			address -= memory.get_hhdm_offset()
		}
		C.kprintf(c'n1: the port stopped at %.*s: %.*s (0x%llx reads 0x%llx)\n', i32(stage.len),
			stage.str, i32(p.stop.what.len), p.stop.what.str, address, u64(p.stop.value))
	}
	now := p.condition()
	if now.known {
		C.kprintf(c'n1: link 0x%llx, status 0x%llx, reset 0x%llx, lane 0x%llx, PERST# 0x%llx, LTSSM 0x%llx\n',
			u64(now.link), u64(now.status), u64(now.reset), u64(now.lane), u64(now.perst),
			u64(now.ltssm & 0x3f))
	}
	// The data of a message, 0xa5a0 and 0x100 more for each function, with the number of
	// the message in its low five bits; or nothing, if a function never signalled.
	C.kprintf(c'n1: last messages 0x%llx, 0x%llx, 0x%llx\n', u64(p.last_message(bus.control)),
		u64(p.last_message(bus.alpha)), u64(p.last_message(bus.beta)))
	for function in 0 .. port.functions {
		fault := p.fault(function)
		if fault.refused {
			C.kprintf(c'n1: function %d was refused 0x%llx (status 0x%llx)\n', i32(function),
				fault.address, u64(fault.status))
		}
	}
}

// Before a restart, if the port was opened.
pub fn park() {
	mut p := n1_board_port
	if p != unsafe { nil } {
		p.park()
	}
}

fn opened(context voidptr) &port.Port {
	return unsafe { &port.Port(context) }
}

fn n1_config_read32(context voidptr, function int, offset u32) u32 {
	return opened(context).config_read32(function, offset)
}

fn n1_config_write32(context voidptr, function int, offset u32, value u32) {
	opened(context).config_write32(function, offset, value)
}

fn n1_register_read32(context voidptr, function int, offset u32) u32 {
	return opened(context).register_read32(function, offset)
}

fn n1_register_write32(context voidptr, function int, offset u32, value u32) {
	opened(context).register_write32(function, offset, value)
}

fn n1_master(context voidptr, function int, on bool) bool {
	mut p := opened(context)
	return p.master(function, on)
}

fn n1_cycle(context voidptr) int {
	mut p := opened(context)
	if p.cycle() {
		return 0
	}
	report()
	return failure(p)
}

fn n1_enumerate(context voidptr) int {
	mut p := opened(context)
	if p.enumerate() {
		return 0
	}
	report()
	return failure(p)
}

// The stage it stopped at, or -1 for a call that came when it could not.
fn failure(p &port.Port) int {
	return if p.stop.what.len != 0 { int(p.stop.stage) } else { -1 }
}

// Memory a function reaches. One run of physical pages when there is one as long, else
// pages from anywhere, side by side in kernel addresses nothing else uses.
fn n1_allocate(context voidptr, function int, size u64) bus.Memory {
	mut p := opened(context)
	if function < 0 || function >= port.functions || size == 0 || size > port.dma_end - port.dma_first {
		return bus.Memory{}
	}
	length := (size + port.dma_page - 1) & ~(port.dma_page - 1)
	mut cpu_address := u64(0)
	physical := u64(memory.pmm_alloc_aligned_fallible(length / memory.page_size, port.dma_page / memory.page_size))
	if physical != 0 {
		cpu_address = physical + memory.get_hhdm_offset()
	} else {
		// Zeroed pages with an unmapped one at either end, which is what a stack gets.
		cpu_address = u64(memory.kernel_stack_alloc(length))
		if cpu_address == 0 {
			println('n1: no memory')
			return bus.Memory{}
		}
	}
	n1_board_lock.acquire()
	address := p.reserve(length)
	mut mapped := address != 0
	for offset := u64(0); mapped && offset < length; offset += port.dma_page {
		mapped = p.map_page(address + offset, memory.kernel_virt2phys(cpu_address + offset))
	}
	// Not given back even when this fails: the DART may have been told of some of it.
	published := mapped && p.publish()
	n1_board_lock.release()
	if !published {
		println('n1: no addresses for memory of the N1')
		report()
		return bus.Memory{}
	}
	return bus.Memory{
		cpu:     voidptr(cpu_address)
		address: address
		size:    size
	}
}

fn n1_wait_us(_context voidptr, us u32) {
	if us >= 1000 {
		devcore.sleep_ms((u64(us) + 999) / 1000)
	} else {
		timer.busywait_us(u64(us))
	}
}
