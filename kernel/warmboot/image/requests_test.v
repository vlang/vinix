// SPDX-License-Identifier: GPL-2.0-or-later
module image

fn request_records(ids []RequestId, addresses []u64) []u8 {
	mut records := []u8{len: 24 + request_bytes * ids.len}
	write_word(mut records, 0, base0)
	write_word(mut records, 8, base1)
	write_word(mut records, 16, base_revision)
	for i, id in ids {
		at := 24 + i * request_bytes
		write_word(mut records, at, common0)
		write_word(mut records, at + 8, common1)
		write_word(mut records, at + 16, id.high)
		write_word(mut records, at + 24, id.low)
		write_word(mut records, at + 40, addresses[i])
	}
	return records
}

fn test_binds_inherited_responses_and_replacements_by_id() {
	first := RequestId{0x1234, 0x1}
	second := RequestId{0x1234, 0x2}
	current := request_records([first, second], [u64(0x8888), 0x9999])
	mut replacement := request_records([second, first], [u64(0), 0])
	assert bind_requests(current, mut replacement, [Response{first, u64(0x6666)}])
	assert le(replacement, 16, 8) == 0
	assert le(replacement, 24 + 40, 8) == 0x9999
	assert le(replacement, 24 + request_bytes + 40, 8) == 0x6666
}

fn test_refuses_unknown_revisions_duplicates_and_prebound_records() {
	id := RequestId{0x1234, 0x1}
	current := request_records([id], [u64(0x8888)])
	mut replacement := request_records([RequestId{0x1234, 0x2}], [u64(0)])
	assert !bind_requests(current, mut replacement, [])
	replacement = request_records([id, id], [u64(0), 0])
	assert !bind_requests(current, mut replacement, [])
	replacement = request_records([id], [u64(0x2222)])
	assert !bind_requests(current, mut replacement, [])
	replacement = request_records([id], [u64(0)])
	write_word(mut replacement, 24 + 32, 1)
	assert !bind_requests(current, mut replacement, [])
	replacement = request_records([id], [u64(0)])
	write_word(mut replacement, 16, 4)
	assert !bind_requests(current, mut replacement, [])
}

fn test_refuses_partial_record() {
	id := RequestId{0x1234, 0x1}
	current := request_records([id], [u64(0x8888)])
	replacement := request_records([id], [u64(0)])
	mut partial := replacement[..replacement.len - 1].clone()
	assert !bind_requests(current, mut partial, [])
}
