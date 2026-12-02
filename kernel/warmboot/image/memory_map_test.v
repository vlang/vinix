// SPDX-License-Identifier: GPL-2.0-or-later
module image

fn test_arena_splits_original_usable_region_without_consuming_old_reservation() {
	original := [
		MemoryRegion{0x8000, 0x4000, u64(1)},
		MemoryRegion{0x10000, 0x10000, usable},
		MemoryRegion{0x20000, 0x8000, kernel_and_modules},
	]
	mut result := []MemoryRegion{len: original.len + 2}
	assert (reserve_arm64_arena(original, 0x14000, 0x8000, mut result) or { -1 }) == 5
	assert result == [
		original[0],
		MemoryRegion{0x10000, 0x4000, usable},
		MemoryRegion{0x14000, 0x8000, kernel_and_modules},
		MemoryRegion{0x1c000, 0x4000, usable},
		original[2],
	]
	assert (reserve_arm64_arena(original, 0x10000, 0x4000, mut result) or { -1 }) == 4
	assert result[1] == MemoryRegion{0x10000, 0x4000, kernel_and_modules}
	assert result[2] == MemoryRegion{0x14000, 0xc000, usable}
}

fn test_refuses_crossing_a_hole_or_a_reserved_region() {
	original := [
		MemoryRegion{0x4000, 0x4000, usable},
		MemoryRegion{0xc000, 0x4000, usable},
		MemoryRegion{0x10000, 0x4000, u64(1)},
	]
	mut result := []MemoryRegion{len: original.len + 2}
	assert reserve_arm64_arena(original, 0x4000, 0x8000, mut result) == none
	assert reserve_arm64_arena(original, 0xc000, 0x8000, mut result) == none
	assert reserve_arm64_arena(original, 0xc000, 0x3000, mut result) == none
	assert reserve_arm64_arena(original, 0xffffffffffffc000, 0x4000, mut result) == none
	assert result[0] == MemoryRegion{}
}
