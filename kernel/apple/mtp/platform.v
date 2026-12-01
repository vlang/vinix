// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Where the MTP is, from iBoot's own tree: its CPU and mailbox (/arm-io/mtp), its DART
// with the address filter (/arm-io/dart-mtp) and the FIFO (/arm-io/dockchannel-mtp).
// Which register is which is from Linux's t6050-max.dtsi and j716c.dts, which were made
// from this tree, and from m1n1 src/dapf.c for the filter. A tree that is not as expected
// is left alone, and the reason printed: on the first boots the console is all there is.
module mtp

import apple.mtp.mtpcore
import devicetree

// The mailbox of an ASC of this kind, from its first register.
const asc_mailbox = u64(0x8000)
const mailbox_span = u64(0x840)
const asc_span = u64(0x50)
// Of the FIFO's six ranges, in this order: what all have in common, interrupts, our
// side's configuration and data, and the other side's.
const fifo_ranges = 6
const fifo_interrupts = 1
const fifo_data = 3
const segment_bytes = u32(32)
// Above this is memory, below it everything else.
const memory_start = u64(0x10000000000)

struct Plan {
mut:
	asc           devicetree.DTReg
	dart          devicetree.DTReg
	filter        devicetree.DTReg
	filter_list   &u8 = unsafe { nil }
	filter_length u32
	stream        u32
	dva           u64
	dva_size      u64
	sram          u64
	sram_size     u64
	interrupts    devicetree.DTReg
	fifo          devicetree.DTReg
	fifo_size     u32
	free_mask     u32
	has_stm       bool
}

fn refuse(reason string) bool {
	C.kprintf(c'mtp: device tree: %.*s\n', i32(reason.len), reason.str)
	return false
}

fn compatible(node &devicetree.DTNode, value string) bool {
	list := devicetree.get_string_list(node, 'compatible') or { return false }
	defer { unsafe { list.free() } }
	for item in list {
		if item == value {
			return true
		}
	}
	return false
}

fn usable(r devicetree.DTReg, minimum u64) bool {
	return r.base != 0 && r.base & 3 == 0 && r.size >= minimum && r.size <= 0x1000000
		&& r.base < memory_start && r.size <= memory_start - r.base
}

// Words of properties are as Apple writes them, little-endian.
fn word(node &devicetree.DTNode, name string) ?u32 {
	property := devicetree.get_property(node, name)?
	if property.len != 4 {
		return none
	}
	return devicetree.get_le_u32(node, name)
}

fn role(node &devicetree.DTNode) bool {
	value := devicetree.get_string_prop(node, 'role') or { return false }
	return value == 'MTP'
}

fn little64(data &u8) u64 {
	mut value := u64(0)
	for i := 7; i >= 0; i-- {
		value = value << 8 | u64(unsafe { data[i] })
	}
	return value
}

// The SRAM the firmware is in: its first segment, and what follows that without a gap. A
// segment is 32 bytes: where it is, where the firmware sees it, where it was to go, how
// long it is, and flags.
fn discover_sram(node &devicetree.DTNode, mut plan Plan) bool {
	list := devicetree.get_property(node, 'segment-ranges') or {
		return refuse('no firmware for the MTP')
	}
	if list.len == 0 || list.len % segment_bytes != 0 {
		return refuse('the firmware of the MTP is not laid out as expected')
	}
	data := unsafe { &u8(list.data) }
	mut end := little64(data)
	plan.sram = end
	for at := u32(0); at < list.len; at += segment_bytes {
		start := unsafe { little64(data + at) }
		size := unsafe { little64(data + at + 24) } & 0xffffffff
		if start != end {
			break
		}
		end = start + size
	}
	plan.sram_size = ((end + mtpcore.dart_page - 1) & ~(mtpcore.dart_page - 1)) - plan.sram
	if plan.sram & (mtpcore.dart_page - 1) != 0 || !usable(devicetree.DTReg{ base: plan.sram, size: plan.sram_size }, mtpcore.dart_page) {
		return refuse('the firmware of the MTP is not where it was expected')
	}
	return true
}

fn discover_cpu(node &devicetree.DTNode, mut plan Plan) bool {
	if !role(node) || !compatible(node, 'iop,ascwrap-v6') {
		return refuse('/arm-io/mtp is not the coprocessor expected')
	}
	regs := devicetree.get_translated_reg_ranges(node) or { return refuse('no registers of the MTP') }
	defer { unsafe { regs.free() } }
	if regs.len == 0 || !usable(regs[0], asc_mailbox + mailbox_span) {
		return refuse('the registers of the MTP are not those expected')
	}
	plan.asc = regs[0]
	return discover_sram(node, mut plan)
}

fn discover_dart(node &devicetree.DTNode, mtp_node &devicetree.DTNode, mut plan Plan) bool {
	if !compatible(node, 'dart,t8110') || (word(node, 'page-size') or { u32(0) }) != u32(mtpcore.dart_page) {
		return refuse('no DART for the MTP that is known')
	}
	// The one mapper below it is the MTP's, and its number the stream's.
	handle := word(mtp_node, 'iommu-parent') or { return refuse('the MTP has no mapper') }
	mapper := devicetree.find_phandle(handle) or { return refuse('the mapper of the MTP is missing') }
	if mapper.parent != node || !compatible(mapper, 'iommu-mapper') {
		return refuse('the mapper of the MTP is not below its DART')
	}
	plan.stream = word(mapper, 'reg') or { return refuse('the mapper of the MTP has no stream') }
	if plan.stream > 15 {
		return refuse('the stream of the MTP is not one of the DART')
	}
	instance := devicetree.get_property(node, 'instance') or {
		return refuse('the DART does not name its registers')
	}
	filter := mtpcore.filter_instance(unsafe { &u8(instance.data) }, instance.len)
	regs := devicetree.get_translated_reg_ranges(node) or {
		return refuse('no registers of the DART')
	}
	defer { unsafe { regs.free() } }
	if filter < 1 || filter >= regs.len || !usable(regs[0], 0x8400)
		|| !usable(regs[filter], 0x40 * u64(mtpcore.filter_slots)) {
		return refuse('the registers of the DART are not those expected')
	}
	plan.dart = regs[0]
	plan.filter = regs[filter]
	list := devicetree.get_property(node, 'dapf-instance-0') or {
		return refuse('the DART has no list for its filter')
	}
	if list.len == 0 || list.len % mtpcore.filter_record != 0
		|| list.len / mtpcore.filter_record > mtpcore.filter_slots {
		return refuse('the list for the filter is not laid out as expected')
	}
	plan.filter_list = unsafe { &u8(list.data) }
	plan.filter_length = list.len
	plan.dva = devicetree.get_le_u64(node, 'vm-base') or { return refuse('the DART has no window') }
	plan.dva_size = devicetree.get_le_u64(node, 'vm-size') or {
		return refuse('the DART has no window')
	}
	if plan.dva == 0 || plan.dva & (mtpcore.dart_page - 1) != 0 || plan.dva_size < memory_bytes
		|| plan.dva >> 43 != 0 || plan.dva_size > u64(1) << 32 {
		return refuse('the window of the DART is not the one expected')
	}
	return true
}

fn discover_fifo(node &devicetree.DTNode, mut plan Plan) bool {
	if !compatible(node, 'dockchannel,t8002') || (word(node, 'channel-number') or { u32(1) }) != 0 {
		return refuse('/arm-io/dockchannel-mtp is not the FIFO expected')
	}
	regs := devicetree.get_translated_reg_ranges(node) or { return refuse('no registers of the FIFO') }
	defer { unsafe { regs.free() } }
	if regs.len != fifo_ranges || !usable(regs[fifo_interrupts], 8) || !usable(regs[fifo_data], 0x30) {
		return refuse('the registers of the FIFO are not those expected')
	}
	plan.interrupts = regs[fifo_interrupts]
	plan.fifo = regs[fifo_data]
	plan.fifo_size = word(node, 'fifo-size') or { u32(0) }
	if plan.fifo_size < 0x100 || plan.fifo_size > 0x10000 || plan.fifo_size & 3 != 0 {
		return refuse('the FIFO is not as large as expected')
	}
	// m1n1 has to leave the rest of that register out of it (src/dockchannel_uart.c).
	plan.free_mask = word(node, 'dock-wstat-mask') or { u32(0) }
	if plan.free_mask == 0 {
		plan.free_mask = 0xffff_ffff
	}
	if plan.free_mask < plan.fifo_size {
		return refuse('the FIFO does not say how much room there is')
	}
	transport := devicetree.find_node('/arm-io/dockchannel-mtp/mtp-transport') or {
		return refuse('no transport over the FIFO')
	}
	if !role(transport) {
		return refuse("the transport over the FIFO is not the MTP's")
	}
	devicetree.find_node('/arm-io/dockchannel-mtp/mtp-transport/keyboard') or {
		return refuse('no keyboard on the MTP')
	}
	plan.has_stm = true
	devicetree.find_node('/arm-io/dockchannel-mtp/mtp-transport/stm') or { plan.has_stm = false }
	return true
}

fn overlap(a devicetree.DTReg, b devicetree.DTReg) bool {
	return a.base < b.base + b.size && b.base < a.base + a.size
}

fn discover(mut plan Plan) bool {
	chip := devicetree.adt_chip_id()
	if chip != 0x6050 {
		C.kprintf(c'mtp: no known keyboard in SoC 0x%llx\n', u64(chip))
		return false
	}
	node := devicetree.find_node('/arm-io/mtp') or { return refuse('no /arm-io/mtp') }
	dart := devicetree.find_node('/arm-io/dart-mtp') or { return refuse('no /arm-io/dart-mtp') }
	fifo := devicetree.find_node('/arm-io/dockchannel-mtp') or {
		return refuse('no /arm-io/dockchannel-mtp')
	}
	if !discover_cpu(node, mut plan) || !discover_dart(dart, node, mut plan)
		|| !discover_fifo(fifo, mut plan) {
		return false
	}
	apertures := [plan.asc, plan.dart, plan.filter, plan.interrupts, plan.fifo,
		devicetree.DTReg{ base: plan.sram, size: plan.sram_size }]!
	for i in 0 .. apertures.len {
		for j in i + 1 .. apertures.len {
			if overlap(apertures[i], apertures[j]) {
				return refuse('registers of the MTP overlap')
			}
		}
	}
	return true
}

// What the tree says, before any of it is touched.
fn show(plan &Plan) {
	C.kprintf(c'mtp: CPU 0x%llx, DART 0x%llx, stream %d, window 0x%llx, filter 0x%llx with %d ranges\n',
		plan.asc.base, plan.dart.base, i32(plan.stream), plan.dva, plan.filter.base,
		i32(plan.filter_length / mtpcore.filter_record))
	C.kprintf(c'mtp: SRAM 0x%llx, 0x%llx bytes, FIFO 0x%llx of %d bytes, interrupts 0x%llx\n',
		plan.sram, plan.sram_size, plan.fifo.base, i32(plan.fifo_size), plan.interrupts.base)
}
