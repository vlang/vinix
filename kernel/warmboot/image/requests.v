// SPDX-License-Identifier: GPL-2.0-or-later
module image

const common0 = u64(0xc7b1dd30df4c8b88)
const common1 = u64(0x0a82e883a194f07b)
const base0 = u64(0xf9562b2d5c95a6c8)
const base1 = u64(0x6a7b384944536bdc)
const base_revision = u64(2)
const request_bytes = 48

pub struct RequestId {
pub:
	high u64
	low  u64
}

// Responses that describe the loaded image or the CPUs are built for the
// replacement boot. The remaining requests may reuse the firmware responses.
pub struct Response {
pub:
	id      RequestId
	address u64
}

fn request_at(records []u8, index int) bool {
	return le(records, index, 8) == common0 && le(records, index + 8, 8) == common1
}

fn request_id(records []u8, index int) RequestId {
	return RequestId{le(records, index + 16, 8), le(records, index + 24, 8)}
}

fn find_request(records []u8, id RequestId) ?int {
	mut found := -1
	for index := 0; index + request_bytes <= records.len; index += 8 {
		if request_at(records, index) && request_id(records, index) == id {
			if found >= 0 {
				return none
			}
			found = index
		}
	}
	if found == -1 {
		return none
	}
	return found
}

fn matching_address(current []u8, id RequestId, revision u64, overrides []Response) ?u64 {
	index := find_request(current, id)?
	// A boot response for a newer request revision may have different semantics.
	if le(current, index + 32, 8) != revision {
		return none
	}
	for response in overrides {
		if response.id == id {
			return response.address
		}
	}
	return le(current, index + 40, 8)
}

fn write_word(mut records []u8, index int, value u64) {
	for i in 0 .. 8 {
		records[index + i] = u8(value >> (8 * i))
	}
}

// Both slices are the bytes between their Limine start and end markers. Bind
// only identical request IDs and revisions, with explicit replacements for
// image- or CPU-specific responses. The caller discards the staged image if
// any of its requests cannot be satisfied.
pub fn bind_requests(current []u8, mut staged []u8, overrides []Response) bool {
	mut found_base := false
	mut requests := 0
	for index := 0; index + 16 <= staged.len; index += 8 {
		first := le(staged, index, 8)
		if first == base0 && le(staged, index + 8, 8) == base1 {
			if found_base || index + 24 > staged.len
				|| le(staged, index + 16, 8) != base_revision {
				return false
			}
			found_base = true
			write_word(mut staged, index + 16, 0)
		}
		if !request_at(staged, index) {
			continue
		}
		if index + request_bytes > staged.len || le(staged, index + 40, 8) != 0 {
			return false
		}
		id := request_id(staged, index)
		if find_request(staged, id) or { -1 } != index {
			return false
		}
		address := matching_address(current, id, le(staged, index + 32, 8), overrides) or {
			return false
		}
		write_word(mut staged, index + 40, address)
		requests++
	}
	return found_base && requests > 0
}
