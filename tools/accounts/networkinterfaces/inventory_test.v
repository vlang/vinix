// SPDX-License-Identifier: GPL-2.0-or-later
module networkinterfaces

import encoding.binary

fn put_attribute(mut body []u8, kind u16, value []u8) {
	header := body.len
	body << []u8{len: aligned(4 + value.len)}
	binary.little_endian_put_u16_at(mut body, u16(4 + value.len), header)
	binary.little_endian_put_u16_at(mut body, kind, header + 2)
	copy(mut body[header + 4..], value)
}

fn test_address_uses_local_ip_and_extended_flags() {
	mut body := [u8(2), 28, 128, 0, 2, 0, 0, 0]
	put_attribute(mut body, 1, [u8(192), 0, 2, 1])
	put_attribute(mut body, 2, [u8(192), 0, 2, 7])
	put_attribute(mut body, 8, [u8(0), 2, 0, 0])
	index, address := decode_address(body) or { panic(err) }
	assert index == 2
	assert address == Address{'ipv4', '192.0.2.7', 28, 0, 512}
	body[1] = 33
	if _, _ := decode_address(body) {
		assert false, 'accepted an invalid IPv4 prefix'
	}
}

fn test_link_remains_in_inventory_without_addresses() {
	mut body := []u8{len: 16}
	binary.little_endian_put_u16_at(mut body, 1, 2)
	binary.little_endian_put_u32_at(mut body, 7, 4)
	binary.little_endian_put_u32_at(mut body, 1, 8)
	put_attribute(mut body, 3, 'eth-test\x00'.bytes())
	put_attribute(mut body, 16, [u8(2)])
	inventory := decode_inventory([body], []) or { panic(err) }
	assert inventory.interfaces == [Interface{
		index:     7
		name:      'eth-test'
		link_type: 1
		admin_up:  true
		operstate: 'down'
	}]
	if _ := decode_inventory([body, body], []) {
		assert false, 'accepted a duplicate interface index'
	}
}

fn test_dump_rejects_a_bad_sequence_and_interrupted_or_short_records() {
	mut record := []u8{len: 20}
	binary.little_endian_put_u32(mut record, u32(record.len))
	binary.little_endian_put_u16_at(mut record, nlmsg_done, 4)
	binary.little_endian_put_u32_at(mut record, 1, 8)
	mut response := Dump{}
	if _ := response.parse(record, rtm_newlink, 2) {
		assert false, 'accepted a different sequence'
	}
	if _ := response.parse(record[..18], rtm_newlink, 1) {
		assert false, 'accepted a truncated record'
	}
	binary.little_endian_put_u16_at(mut record, nlm_f_dump_intr, 6)
	if _ := response.parse(record, rtm_newlink, 1) {
		assert false, 'accepted an interrupted dump'
	}
	assert !response.done
	binary.little_endian_put_u16_at(mut record, 0, 6)
	response.parse(record, rtm_newlink, 1) or { panic(err) }
	assert response.done
}
