// SPDX-License-Identifier: GPL-2.0-or-later
module image

// The ARM64 Vinix linker places the kernel in this 1 GiB translation-table
// window. The handoff prepares the replacement mappings in that window while
// the current image still owns the active page tables.
pub const arm64_base = u64(0xffffffff80000000)
pub const arm64_window = u64(1) << 30
const page = u64(4096)
const elf_header = 64
const program_header = 56
const request_start = [u64(0xf6b8f4b39de7d1ae), 0xfab91a6940fcb9cf, 0x785c6ed015d3e316,
	0x181e920a7852b9d9]!
const request_end = [u64(0xadc0e0531bb10d03), 0x9572709f31764c62]!

pub struct Segment {
pub:
	file_offset  u64
	file_size    u64
	image_offset u64
	memory_size  u64
}

pub struct Plan {
pub:
	entry u64
	// Text (RX), read-only data (R), writable data including BSS (RW).
	segments   [3]Segment
	image_size u64
	// Image offsets delimit the Limine records, excluding the two markers.
	requests_start u64
	requests_end   u64
}

// The caller supplies a separate, page-aligned allocation. Clear the gaps
// and BSS before copying file bytes. The active kernel is never a target.
pub fn stage_arm64(data []u8, mut destination []u8) ?Plan {
	plan := arm64(data)?
	if plan.image_size > u64(destination.len) {
		return none
	}
	unsafe {
		C.memset(destination.data, 0, plan.image_size)
		for segment in plan.segments {
			C.memcpy(voidptr(u64(destination.data) + segment.image_offset),
				voidptr(u64(data.data) + segment.file_offset), segment.file_size)
		}
	}
	return plan
}

fn le(data []u8, offset int, width int) u64 {
	mut value := u64(0)
	for i in 0 .. width {
		value |= u64(data[offset + i]) << (i * 8)
	}
	return value
}

fn fits(offset u64, length u64, size u64) bool {
	return offset <= size && length <= size - offset
}

fn align_page(value u64) u64 {
	return (value + page - 1) & ~(page - 1)
}

fn request_range(data []u8, segment Segment) ?(u64, u64) {
	mut start := u64(0)
	mut end := u64(0)
	for offset := u64(0); offset + 16 <= segment.file_size; offset += 8 {
		index := int(segment.file_offset + offset)
		first := le(data, index, 8)
		if first == request_start[0] && offset + 32 <= segment.file_size
			&& le(data, index + 8, 8) == request_start[1]
			&& le(data, index + 16, 8) == request_start[2]
			&& le(data, index + 24, 8) == request_start[3] {
			if start != 0 || end != 0 {
				return none
			}
			start = offset + 32
		}
		if first == request_end[0] && le(data, index + 8, 8) == request_end[1] {
			if start == 0 || end != 0 || offset < start + 48 {
				return none
			}
			end = offset
		}
	}
	if end == 0 {
		return none
	}
	return segment.image_offset + start, segment.image_offset + end
}

// Validate the entire load plan before the caller allocates boot memory or
// stops a device. The three load segments are the ABI of linker-aarch64.ld.
pub fn arm64(data []u8) ?Plan {
	if data.len < elf_header || le(data, 0, 4) != 0x464c457f
		|| data[4] != 2 || data[5] != 1 || data[6] != 1
		|| le(data, 16, 2) != 2 || le(data, 18, 2) != 183 || le(data, 20, 4) != 1
		|| le(data, 52, 2) != elf_header || le(data, 54, 2) != program_header
		|| le(data, 56, 2) != 3 {
		return none
	}
	entry := le(data, 24, 8)
	table := le(data, 32, 8)
	if table < elf_header || !fits(table, 3 * program_header, u64(data.len)) {
		return none
	}

	mut load_segments := [3]Segment{}
	mut image_size := u64(0)
	mut file_end := table + 3 * program_header
	for i, flags in [u64(5), 4, 6]! {
		header := int(table) + i * program_header
		file_offset := le(data, header + 8, 8)
		address := le(data, header + 16, 8)
		file_size := le(data, header + 32, 8)
		memory_size := le(data, header + 40, 8)
		alignment := le(data, header + 48, 8)
		if le(data, header, 4) != 1 || le(data, header + 4, 4) != flags
			|| address != le(data, header + 24, 8) || address < arm64_base
			|| alignment < page || alignment > arm64_window || alignment & (alignment - 1) != 0
			|| (address ^ file_offset) & (alignment - 1) != 0
			|| (address | file_offset) & (page - 1) != 0
			|| file_offset < file_end || !fits(file_offset, file_size, u64(data.len))
			|| file_size == 0 || file_size > memory_size {
			return none
		}
		offset := address - arm64_base
		if (i == 0 && offset != 0) || offset < image_size
			|| !fits(offset, memory_size, arm64_window) {
			return none
		}
		load_segments[i] = Segment{
			file_offset:  file_offset
			file_size:    file_size
			image_offset: offset
			memory_size:  memory_size
		}
		image_size = align_page(offset + memory_size)
		file_end = file_offset + file_size
	}
	if entry < arm64_base || entry - arm64_base >= load_segments[0].file_size || entry & 3 != 0 {
		return none
	}
	requests_start, requests_end := request_range(data, load_segments[2]) or { return none }
	return Plan{
		entry:          entry
		segments:       load_segments
		image_size:     image_size
		requests_start: requests_start
		requests_end:   requests_end
	}
}
