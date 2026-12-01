// SPDX-License-Identifier: GPL-2.0-or-later
module main

fn attr(name string, values ...string) []u8 {
	mut encoded := []u8{}
	for value in values { encoded << octets(value) }
	return tlv(0x30, [...octets(name), ...tlv(0x31, encoded)])
}

fn entry_packet(attrs []u8) []u8 {
	return [...octets('cn=Alice,dc=example,dc=test'), ...tlv(0x30, attrs)]
}

fn test_exact_entry_and_case_preserved() ! {
	value := parse_entry(entry_packet([...attr('UID', 'alice'),
		...attr('mail', 'Alice+Work@example.test')]),
		'alice')!
	assert value == Review{'alice', 'Alice+Work@example.test'}
}

fn test_entry_requires_one_exact_uid_and_one_safe_principal() ! {
	for invalid in [
		entry_packet([...attr('uid', 'Alice'), ...attr('mail', 'alice@example.test')]),
		entry_packet([...attr('uid', 'alice', 'other'), ...attr('mail', 'alice@example.test')]),
		entry_packet([...attr('uid', 'alice'),
			...attr('mail', 'alice@example.test', 'other@example.test')]),
		entry_packet([...attr('uid', 'alice'), ...attr('mail', 'alice@example.test'),
			...attr('mail', 'other@example.test')]),
		entry_packet([...attr('uid', 'alice'), ...attr('mail', 'alice no-login@example.test')]),
		entry_packet([...attr('uid', 'alice'), ...attr('mail', 'alice@@example.test')]),
		entry_packet(attr('uid', 'alice')),
	] {
		if _ := parse_entry(invalid, 'alice') {
			assert false, 'accepted an unusable directory mapping'
		}
	}
}

fn test_ber_decoding_rejects_oversized_or_truncated_fields() ! {
	assert decode_length([u8(0x84), 0, 0, 0, 3])! == 3
	assert decode_length([u8(0x82), 0x40, 0])! == message_limit
	for bytes in [[u8(0x04), 0x80], [u8(0x04), 0x84, 0, 0], [u8(0x04), 3, 0],
		[u8(0x04), 0x82, 0x40, 1], [u8(0x04), 0x84, 0xff, 0xff, 0xff, 0xff]] {
		mut reader := Reader{ input: bytes }
		if _ := reader.next() {
			assert false, 'accepted malformed LDAP length'
		}
	}
}

fn test_result_requires_expected_id_and_no_unsolicited_metadata() ! {
	bind := [u8(0x0a), 1, 0, 4, 0, 4, 0]
	good := [u8(2), 1, 1, ...tlv(0x61, bind)]
	success(parse_reply(good, 1)!, 0x61)!
	if _ := parse_reply(good, 2) {
		assert false, 'accepted wrong message ID'
	}
	if _ := parse_reply([...good, u8(0xa0), 0], 1) {
		assert false, 'accepted unsolicited controls'
	}
	success(Element{0x61, [...bind, u8(0xa3), 0]}, 0x61) or { return }
	assert false, 'accepted a result containing a referral'
}
