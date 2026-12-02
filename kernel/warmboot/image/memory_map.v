// SPDX-License-Identifier: GPL-2.0-or-later
module image

const usable = u64(0)
const kernel_and_modules = u64(6)
const arm64_pmm_page = u64(0x4000)

pub struct MemoryRegion {
pub:
	base   u64
	length u64
	kind   u64
}

// Build a Limine-compatible map from the original firmware memory map. The
// new PMM must not allocate the replacement kernel, stack or handoff data.
// Using the original map lets subsequent handoffs reclaim an earlier arena.
// Current and next must be distinct buffers.
pub fn reserve_arm64_arena(current []MemoryRegion, base u64, length u64,
	mut next []MemoryRegion) ?int {
	if length == 0 || (base | length) & (arm64_pmm_page - 1) != 0
		|| base > ~u64(0) - length {
		return none
	}
	limit := base + length
	mut previous := u64(0)
	mut containing := -1
	for i, region in current {
		if region.base < previous || region.base > ~u64(0) - region.length {
			return none
		}
		previous = region.base + region.length
		if region.kind == usable && region.base <= base && limit <= previous {
			containing = i
		}
	}
	if containing < 0 {
		return none
	}
	region := current[containing]
	region_end := region.base + region.length
	count := current.len + int(region.base != base) + int(region_end != limit)
	if count > next.len {
		return none
	}
	mut index := 0
	for i, old in current {
		if i != containing {
			next[index] = old
			index++
			continue
		}
		if old.base != base {
			next[index] = MemoryRegion{old.base, base - old.base, usable}
			index++
		}
		next[index] = MemoryRegion{base, length, kernel_and_modules}
		index++
		if region_end != limit {
			next[index] = MemoryRegion{limit, region_end - limit, usable}
			index++
		}
	}
	return index
}
