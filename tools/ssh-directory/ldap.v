// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import net.openssl

const message_limit = 16 * 1024

struct Element {
	tag     u8
	payload []u8
}

struct Reader {
	input []u8
mut:
	offset int
}

// LDAP uses definite BER lengths. Accept fixed-width prefixes while capping
// allocation before reading server data.
fn length_width(first u8) !int {
	if first < 128 { return 0 }
	if first < 0x81 || first > 0x84 { return error('unsupported LDAP message length') }
	return int(first & 0x7f)
}

fn decode_length(header []u8) !int {
	width := length_width(header[0])!
	if width == 0 { return int(header[0]) }
	if header.len != width + 1 {
		return error('invalid LDAP message length')
	}
	mut length := 0
	for byte in header[1..] {
		length = length * 256 + int(byte)
		if length > message_limit { return error('LDAP message exceeds the size limit') }
	}
	return length
}

fn (mut r Reader) next() !Element {
	start := r.offset
	if r.input.len - start < 2 { return error('truncated LDAP field') }
	width := length_width(r.input[start + 1])!
	payload := start + 2 + width
	if payload > r.input.len { return error('truncated LDAP field length') }
	length := decode_length(r.input[start + 1..payload])!
	if length > r.input.len - payload { return error('truncated LDAP field body') }
	r.offset = payload + length
	return Element{r.input[start], r.input[payload..r.offset].clone()}
}

fn (mut r Reader) take(tag u8) ![]u8 {
	field := r.next()!
	if field.tag != tag { return error('unexpected LDAP field') }
	return field.payload
}

fn (r &Reader) done() bool { return r.offset == r.input.len }

fn tlv(tag u8, payload []u8) []u8 {
	mut packet := [tag]
	if payload.len < 128 {
		packet << u8(payload.len)
	} else if payload.len <= 255 {
		packet << [u8(0x81), u8(payload.len)]
	} else {
		packet << [u8(0x82), u8(payload.len >> 8), u8(payload.len & 0xff)]
	}
	packet << payload
	return packet
}

fn octets(value string) []u8 { return tlv(0x04, value.bytes()) }

fn equality(attribute string, value string) []u8 {
	return tlv(0xa3, [...octets(attribute), ...octets(value)])
}

fn message(id u8, kind u8, payload []u8) []u8 {
	return tlv(0x30, [u8(0x02), 1, id, ...tlv(kind, payload)])
}

fn search(id u8, base string, field string, value string) []u8 {
	fields := [u8(0x0a), 1, 2, // Whole subtree.
	0x0a, 1, 0, // Never dereference aliases.
	0x02, 1, 2, // Allow a second result so ambiguity can be detected.
	0x02, 1, 5, // Server search timeout in seconds.
	0x01, 1, 0] // Return values as well as attribute names.
	filter := tlv(0xa0, [...equality('objectClass', 'inetOrgPerson'), ...equality(field, value)])
	return message(id, 0x63, [...octets(base), ...fields, ...filter,
		...tlv(0x30, [...octets('uid'), ...octets('mail')])])
}

fn read_exact(mut ssl openssl.SSLConn, mut buffer []u8) ! {
	mut used := 0
	for used < buffer.len {
		count := ssl.socket_read_into_ptr(unsafe { &buffer[used] }, buffer.len - used)!
		if count <= 0 { return error('truncated LDAP message') }
		used += count
	}
}

fn parse_reply(input []u8, id u8) !Element {
	mut r := Reader{ input: input }
	if r.take(0x02)! != [u8(id)] { return error('unexpected LDAP message ID') }
	operation := r.next()!
	if !r.done() { return error('unexpected LDAP message controls') }
	return operation
}

fn reply(mut ssl openssl.SSLConn, id u8) !Element {
	mut header := []u8{len: 2}
	read_exact(mut ssl, mut header)!
	if header[0] != 0x30 { return error('unexpected LDAP message') }
	width := length_width(header[1])!
	mut rest := []u8{len: width}
	read_exact(mut ssl, mut rest)!
	length := decode_length([u8(header[1]), ...rest])!
	mut payload := []u8{len: length}
	read_exact(mut ssl, mut payload)!
	return parse_reply(payload, id)
}

fn success(operation Element, expected u8) ! {
	if operation.tag != expected { return error('unexpected LDAP result type') }
	mut r := Reader{ input: operation.payload }
	// Consume matchedDN and the diagnostic message without exposing either.
	code := r.take(0x0a)!
	_ = r.take(0x04)!
	_ = r.take(0x04)!
	if code != [u8(0)] || !r.done() { return error('LDAP operation did not complete successfully') }
}

fn parse_entry(input []u8, account string) !Review {
	mut entry := Reader{ input: input }
	name := entry.take(0x04)!
	mut attributes := Reader{ input: entry.take(0x30)! }
	if !entry.done() || name.len == 0 { return error('invalid LDAP search entry') }
	mut uid := ''
	mut principal := ''
	for !attributes.done() {
		mut attribute := Reader{ input: attributes.take(0x30)! }
		kind := attribute.take(0x04)!.bytestr().to_lower()
		mut values := Reader{ input: attribute.take(0x31)! }
		value := values.take(0x04)!.bytestr()
		if !values.done() || !attribute.done() || value == '' {
			return error('LDAP entry must provide single-valued uid and mail')
		}
		match kind {
			'uid' {
				if uid != '' { return error('duplicate LDAP uid attribute') }
				uid = value
			}
			'mail' {
				if principal != '' { return error('duplicate LDAP mail attribute') }
				principal = value
			}
			else { return error('unexpected LDAP search attribute') }
		}
	}
	if uid != account { return error('LDAP uid does not exactly match the requested account') }
	if !valid_directory_principal(principal) {
		return error('LDAP mail is not a valid SSH principal')
	}
	return Review{uid, principal}
}

fn valid_directory_principal(principal string) bool {
	return accountcore.valid_ssh_principal(principal) && principal.count('@') == 1
		&& !principal.starts_with('@') && !principal.ends_with('@')
}

fn search_unique(mut ssl openssl.SSLConn, id u8, base string, field string, value string, account string) !(bool, Review) {
	ssl.write(search(id, base, field, value))!
	first := reply(mut ssl, id)!
	if first.tag == 0x65 {
		success(first, 0x65)!
		return false, Review{}
	}
	if first.tag != 0x64 { return error('LDAP search returned an unexpected response') }
	found := parse_entry(first.payload, account)!
	last := reply(mut ssl, id)!
	if last.tag == 0x64 { return error('directory match is ambiguous') }
	success(last, 0x65)!
	return true, found
}

fn exchange(mut ssl openssl.SSLConn, base string, account string, enrolled_principal string) !(bool, Review) {
	// Anonymous LDAPv3 simple bind. A successful TLS handshake and name
	// check have already completed before sending the directory queries.
	ssl.write(message(1, 0x60, [u8(0x02), 1, 3, 0x04, 0, 0x80, 0]))!
	success(reply(mut ssl, 1)!, 0x61)!
	found, mapping := search_unique(mut ssl, 2, base, 'uid', account, account)!
	if found {
		exists, reverse := search_unique(mut ssl, 3, base, 'mail', mapping.principal, account)!
		if !exists || reverse != mapping {
			return error('LDAP principal changed during review')
		}
	} else if enrolled_principal != '' {
		principal_exists, _ := search_unique(mut ssl, 3, base, 'mail', enrolled_principal, account)!
		account_exists, _ := search_unique(mut ssl, 4, base, 'uid', account, account)!
		if principal_exists || account_exists {
			return error('LDAP enrollment mapping changed during review')
		}
	}
	ssl.write(message(5, 0x42, []u8{})) or {}
	return found, mapping
}
