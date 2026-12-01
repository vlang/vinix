// SPDX-License-Identifier: GPL-2.0-or-later
module mmap

import memory

pub const user_stack_max_frames = 16
const user_stack_sample_span = u64(1024 * 1024)

fn mapped_user_code(pagemap &memory.Pagemap, addr u64) bool {
	range := range_floor(pagemap, addr)
	return range != unsafe { nil } && addr - range.base < range.length
		&& range.prot & prot_exec != 0
}

// Read ABI frame records from the same mapping as the saved user SP.
// The caller pins the pagemap. The lock stabilizes the mappings and resident
// pages, while sibling userspace threads may still write their own memory.
pub fn sample_user_stack(_pagemap &memory.Pagemap, sp u64, fp u64, pc u64) ([user_stack_max_frames]u64, int) {
	mut pcs := [user_stack_max_frames]u64{}
	limit := memory.user_address_limit()
	if pc == 0 || pc >= limit || sp == 0 || sp >= limit { return pcs, 0 }
	mut pagemap := unsafe { _pagemap }
	pagemap.l.acquire()
	defer { pagemap.l.release() }
	if !mapped_user_code(pagemap, pc) { return pcs, 0 }
	pcs[0] = pc
	mut count := 1
	stack := range_floor(pagemap, sp)
	if stack == unsafe { nil } || sp - stack.base >= stack.length || stack.prot & prot_read == 0 {
		return pcs, count
	}
	stack_end := stack.base + stack.length
	end := if stack_end - sp > user_stack_sample_span {
		sp + user_stack_sample_span
	} else {
		stack_end
	}
	mut frame := fp
	for count < pcs.len {
		// AMD64 and AArch64 frame records have two machine words. The
		// usual 16-byte alignment also keeps the record within one page.
		if frame < sp || frame >= end || end - frame < 16 || frame & 15 != 0 { break }
		physical := pagemap.user_page_phys(frame, false) or { break }
		mut record := [2]u64{}
		address := physical + frame % page_size + memory.get_hhdm_offset()
		unsafe { C.memcpy(&record[0], voidptr(address), sizeof(record)) }
		ret := record[1]
		// The return address is after the call and can be on a boundary.
		if ret == 0 || ret >= limit || !mapped_user_code(pagemap, ret - 1) { break }
		pcs[count] = ret
		count++
		if record[0] <= frame { break }
		frame = record[0]
	}
	return pcs, count
}
