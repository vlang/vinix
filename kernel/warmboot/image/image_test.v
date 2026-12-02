// SPDX-License-Identifier: GPL-2.0-or-later
module image

import os

fn put(mut data []u8, offset int, value u64, width int) {
	for i in 0 .. width {
		data[offset + i] = u8(value >> (i * 8))
	}
}

fn executable() []u8 {
	mut data := []u8{len: 0x4000}
	put(mut data, 0, 0x464c457f, 4)
	data[4] = 2
	data[5] = 1
	data[6] = 1
	put(mut data, 16, 2, 2)
	put(mut data, 18, 183, 2)
	put(mut data, 20, 1, 4)
	put(mut data, 24, arm64_base + 4, 8)
	put(mut data, 32, elf_header, 8)
	put(mut data, 52, elf_header, 2)
	put(mut data, 54, program_header, 2)
	put(mut data, 56, 3, 2)
	for i, flags in [u64(5), 4, 6]! {
		header := elf_header + i * program_header
		put(mut data, header, 1, 4)
		put(mut data, header + 4, flags, 4)
		put(mut data, header + 8, u64(i + 1) * page, 8)
		put(mut data, header + 16, arm64_base + u64(i) * page, 8)
		put(mut data, header + 24, arm64_base + u64(i) * page, 8)
		put(mut data, header + 32, 0x200, 8)
		put(mut data, header + 40, if i == 2 { u64(0x1100) } else { 0x200 }, 8)
		put(mut data, header + 48, page, 8)
	}
	for i, word in request_start {
		put(mut data, 0x3020 + 8 * i, word, 8)
	}
	for i, word in request_end {
		put(mut data, 0x3080 + 8 * i, word, 8)
	}
	return data
}

fn test_native_image_layout() {
	plan := arm64(executable()) or { panic('valid image rejected') }
	assert plan.entry == arm64_base + 4
	assert plan.image_size == 0x4000
	assert plan.segments[2].memory_size == 0x1100
	assert plan.segments[2].file_size == 0x200
	assert plan.requests_start == 0x2040
	assert plan.requests_end == 0x2080
}

fn test_refuses_truncated_and_non_native_executables() {
	mut data := executable()
	assert arm64(data[..63]) == none
	assert arm64(data[..0x3100]) == none
	put(mut data, 18, 62, 2)
	assert arm64(data) == none
	put(mut data, 18, 183, 2)
	put(mut data, 32, ~u64(0) - 7, 8)
	assert arm64(data) == none
}

fn test_refuses_non_executable_entry_or_writable_text() {
	mut data := executable()
	put(mut data, 24, arm64_base + 0x2040, 8)
	assert arm64(data) == none
	put(mut data, 24, arm64_base + 4, 8)
	put(mut data, elf_header + 4, 7, 4)
	assert arm64(data) == none
}

fn test_refuses_overlapping_segments_and_overflow() {
	mut data := executable()
	put(mut data, elf_header + 40, 0x1001, 8)
	assert arm64(data) == none
	put(mut data, elf_header + 40, 0x200, 8)
	put(mut data, elf_header + 2 * program_header + 40, ~u64(0), 8)
	assert arm64(data) == none
}

fn test_refuses_ambiguous_or_missing_request_markers() {
	mut data := executable()
	for i, word in request_end {
		put(mut data, 0x3100 + 8 * i, word, 8)
	}
	assert arm64(data) == none
	put(mut data, 0x3100, 0, 8)
	put(mut data, 0x3080, 0, 8)
	assert arm64(data) == none
}

fn test_stage_places_segments_and_zero_fills_without_touching_the_rest() {
	mut data := executable()
	data[0x1000] = 0x81
	data[0x2000] = 0x82
	data[0x3000] = 0x83
	mut staged := []u8{len: 0x5000, init: 0x9c}
	plan := stage_arm64(data, mut staged) or { panic('valid image rejected') }
	assert plan.entry == arm64_base + 4
	assert staged[0] == 0x81
	assert staged[0x1000] == 0x82
	assert staged[0x2000] == 0x83
	assert staged[0x3000] == 0
	assert staged[0x3fff] == 0
	assert staged[0x4000] == 0x9c

	put(mut data, 24, arm64_base + 0x3000, 8)
	assert stage_arm64(data, mut staged) == none
	assert staged[0x2000] == 0x83
}

fn test_optional_linked_kernel() {
	path := os.getenv('VINIX_WARMBOOT_TEST_KERNEL')
	if path == '' {
		return
	}
	data := os.read_bytes(path) or { panic(err.str()) }
	plan := arm64(data) or { panic('linked ARM64 kernel rejected') }
	mut staged := []u8{len: int(plan.image_size)}
	result := stage_arm64(data, mut staged) or { panic('could not stage linked ARM64 kernel') }
	assert plan == result
	for segment in plan.segments {
		assert staged[int(segment.image_offset)..int(segment.image_offset + segment.file_size)] ==
			data[int(segment.file_offset)..int(segment.file_offset + segment.file_size)]
	}
	assert plan.requests_start < plan.requests_end
}
