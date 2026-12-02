// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module memory

import aarch64.cpu
import lib
import limine
import warmboot.image

// The bridge is mapped to the same physical page in both translation
// regimes. It runs with interrupts masked and never uses the old stack.
const warm_bridge_va = u64(0xffffffff40000000)
const warm_table_space = u64(517) * kernel_page_size
const warm_stack_space = u64(0x10000)
const warm_id = image.RequestId{0x91d2376df61b1af9, 0x85a07b80fa62d0f8}

struct WarmTestRequest {
mut:
	id       [4]u64 = [u64(0xc7b1dd30df4c8b88), 0x0a82e883a194f07b, 0x91d2376df61b1af9,
		0x85a07b80fa62d0f8]!
	revision u64
	response u64
}

@[_linker_section: '.requests']
@[cinit]
__global (
	volatile warm_test_request = WarmTestRequest{}
)

struct WarmRegisters {
	root u64
	low  u64
	mair u64
	tcr  u64
}

__global warm_boot_registers WarmRegisters

pub fn capture_warm_registers() {
	warm_boot_registers = WarmRegisters{
		root: cpu.read_ttbr1_el1() & kernel_pte_address_mask
		low:  cpu.read_ttbr0_el1()
		mair: cpu.read_mair_el1()
		tcr:  cpu.read_tcr_el1()
	}
}

pub fn arrived_from_warmboot() bool {
	return warm_test_request.response != 0
}

struct WarmTables {
mut:
	next u64
	end  u64
}

fn (mut tables WarmTables) take() ?u64 {
	if tables.next >= tables.end {
		return none
	}
	page := tables.next
	tables.next += kernel_page_size
	return page
}

fn warm_table(physical u64) &u64 {
	return unsafe { &u64(physical + higher_half) }
}

fn (mut tables WarmTables) get_child(parent u64, index u64) ?u64 {
	ptr := warm_table(parent)
	entry := unsafe { ptr[index] }
	if entry == 0 {
		child := tables.take()?
		unsafe { ptr[index] = child | 3 }
		return child
	}
	if entry & 3 != 3 {
		return none
	}
	return entry & kernel_pte_address_mask
}

fn (mut tables WarmTables) map_page(l1 u64, address u64, physical u64, flags u64) ? {
	l2 := tables.get_child(l1, (address >> 30) & 511)?
	l3 := tables.get_child(l2, (address >> 21) & 511)?
	ptr := warm_table(l3)
	index := (address >> 12) & 511
	if unsafe { ptr[index] } != 0 {
		return none
	}
	unsafe { ptr[index] = physical | flags | arm64_pte_af | arm64_pte_sh_inner | arm64_pte_uxn | 3 }
}

type WarmJump = fn (u64, u64, u64, u64, u64, u64)

fn put_warm_bridge(destination u64) bool {
	mut start := u64(0)
	mut end := u64(0)
	asm volatile aarch64 {
		adr start, f1
		adr end, f2
		b f2
		1:
		msr daifset, #15
		msr pan, #0
		msr tpidr_el1, xzr
		dsb ishst
		msr ttbr0_el1, x1
		msr ttbr1_el1, x0
		msr mair_el1, x2
		msr tcr_el1, x3
		isb
		tlbi vmalle1
		dsb ish
		ic iallu
		isb
		mov sp, x4
		br x5
		2:
		; =r (start)
		  =r (end)
		; ; memory
	}
	length := end - start
	if length == 0 || length > kernel_page_size {
		return false
	}
	unsafe { C.memcpy(voidptr(destination), voidptr(start), length) }
	cpu.sync_instruction_cache(destination, length)
	return true
}

// Exercise the entry path on a uniprocessor QEMU boot before any drivers or
// userspace start. Real machines will need an earlier firmware-state capture
// and explicit CPU and DMA quiescence before they can use this handoff.
pub fn warmboot_entry_selftest() ? {
	saved := warm_boot_registers
	if saved.root == 0 || (saved.tcr >> 16) & 0x3f != 16 || (saved.tcr >> 30) & 3 != 2 {
		return none
	}
	file := limine.kernel_file()
	memmap := memmap_req.response
	if file == unsafe { nil } || file.address == unsafe { nil } || file.size > image.arm64_window
		|| memmap == unsafe { nil } || memmap.entry_count > 1024 {
		return none
	}
	raw := unsafe { (&u8(file.address)).vbytes(int(file.size)) }
	plan := image.arm64(raw)?
	map_count := int(memmap.entry_count)
	mut original := []image.MemoryRegion{len: map_count}
	defer { unsafe { original.free() } }
	for i in 0 .. map_count {
		entry := unsafe { memmap.entries[i] }
		original[i] = image.MemoryRegion{entry.base, entry.length, entry.@type}
	}
	mut next := []image.MemoryRegion{len: map_count + 2}
	defer { unsafe { next.free() } }
	// One 16 KiB metadata page, followed by the packed memory records and
	// pointers. Each record occupies 24 bytes and each pointer 8 bytes.
	meta_size := lib.align_up(page_size + u64(next.len) * 32, page_size)
	span := lib.align_up(plan.image_size + warm_table_space + kernel_page_size +
		warm_stack_space + meta_size, page_size)
	physical := u64(pmm_alloc_fallible(span / page_size))
	if physical == 0 {
		return none
	}
	defer { pmm_free(voidptr(physical), span / page_size) }
	virt := physical + higher_half
	count := image.reserve_arm64_arena(original, physical, span, mut next)?
	mut staged := unsafe { (&u8(virt)).vbytes(int(plan.image_size)) }
	image.stage_arm64(raw, mut staged)?

	bridge := physical + plan.image_size
	stack := bridge + kernel_page_size + warm_stack_space
	meta := stack + higher_half
	address := unsafe { &limine.LimineKernelAddressResponse(meta) }
	map_response := unsafe { &limine.LimineMemmapResponse(meta + 32) }
	regions := unsafe { &limine.LimineMemmapEntry(meta + page_size) }
	list := unsafe { &&limine.LimineMemmapEntry(meta + page_size + u64(next.len) * 24) }
	unsafe {
		*address = limine.LimineKernelAddressResponse{
			physical_base: physical
			virtual_base:  image.arm64_base
		}
		*map_response = limine.LimineMemmapResponse{
			entry_count: u64(count)
			entries:     list
		}
		for i in 0 .. count {
			regions[i] = limine.LimineMemmapEntry{next[i].base, next[i].length, next[i].kind}
			list[i] = &regions[i]
		}
	}
	mut records := unsafe {
		(&u8(virt + plan.requests_start)).vbytes(int(plan.requests_end -
			plan.requests_start))
	}
	overrides := [
		image.Response{image.RequestId{0x71ba76863cc55f63, 0xb2644a48c516a487}, u64(address)},
		image.Response{image.RequestId{0x67cf3d9d378a806f, 0xe304acdfc50c3c62}, u64(map_response)},
		image.Response{warm_id, u64(address)},
	]
	if !image.bind_requests(limine.request_records(), mut records, overrides) {
		return none
	}

	mut tables := WarmTables{
		next: stack + meta_size
		end:  physical + span
	}
	root := tables.take()?
	l1 := tables.take()?
	old_root := warm_table(saved.root)
	old_l1 := unsafe { old_root[511] }
	if old_l1 & 3 != 3 {
		return none
	}
	root_ptr := warm_table(root)
	l1_ptr := warm_table(l1)
	unsafe {
		C.memcpy(root_ptr, old_root, kernel_page_size)
		C.memcpy(l1_ptr, warm_table(old_l1 & kernel_pte_address_mask), kernel_page_size)
		root_ptr[511] = l1 | 3
		l1_ptr[509] = 0
		l1_ptr[510] = 0
	}
	mut attr_index := u64(0)
	for attr_index < 8 && (saved.mair >> (attr_index * 8)) & 0xff != 0xff {
		attr_index++
	}
	if attr_index == 8 {
		return none
	}
	normal := attr_index << 2
	for i, segment in plan.segments {
		flags := normal | if i == 0 {
			arm64_pte_ap_ro
		} else if i == 1 {
			arm64_pte_ap_ro | arm64_pte_pxn
		} else {
			arm64_pte_pxn
		}
		for offset := u64(0); offset < segment.memory_size; offset += kernel_page_size {
			index := segment.image_offset + offset
			tables.map_page(l1, image.arm64_base + index, physical + index, flags)?
		}
	}
	tables.map_page(l1, warm_bridge_va, bridge, normal | arm64_pte_ap_ro)?
	if !put_warm_bridge(bridge + higher_half) {
		return none
	}
	cpu.sync_instruction_cache(virt, plan.segments[0].file_size)
	kernel_pagemap.map_page(warm_bridge_va, bridge, pte_present) or { return none }
	instructions := unsafe { WarmJump(voidptr(warm_bridge_va)) }
	instructions(root, saved.low, saved.mair, saved.tcr, stack + higher_half, plan.entry)
	// The bridge branches directly to the replacement. It never returns.
	panic('ARM64 warmboot bridge returned')
}
