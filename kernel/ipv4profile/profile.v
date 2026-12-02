// SPDX-License-Identifier: GPL-2.0-only
module ipv4profile

pub const option = 'vinix.ipv4='

pub enum Mode {
	dhcp
	static_address
	invalid
}

// Addresses use host order with the first octet in bits 31–24.
pub struct Profile {
pub:
	mode    Mode
	address u32
	prefix  int
	gateway u32
}

pub fn (profile Profile) mask() u32 {
	return if profile.prefix == 0 { u32(0) } else { ~u32(0) << (32 - profile.prefix) }
}

fn decimal(value string, mut cursor &int, max int) ?u32 {
	start := *cursor
	mut number := u32(0)
	for *cursor < value.len {
		ch := value[*cursor]
		if ch < `0` || ch > `9` { break }
		number = number * 10 + u32(ch - `0`)
		unsafe { *cursor += 1 }
		if number > max || (*cursor > start + 1 && value[start] == `0`) { return none }
	}
	if *cursor == start { return none }
	return number
}

fn address(value string, mut cursor &int) ?u32 {
	mut ip := u32(0)
	for octet in 0 .. 4 {
		number := decimal(value, mut cursor, 255)?
		ip = (ip << 8) | number
		if octet != 3 {
			if *cursor == value.len || value[*cursor] != `.` { return none }
			unsafe { *cursor += 1 }
		}
	}
	return ip
}

fn unicast(ip u32) bool {
	first := ip >> 24
	return first != 0 && first != 127 && first < 224 && ip >> 16 != 0xa9fe
}

pub fn valid_gateway(ip u32, mask u32, gateway u32) bool {
	if !unicast(ip) || !unicast(gateway) || gateway == ip { return false }
	network := ip & mask
	broadcast := network | ~mask
	// The physical subnet must never compete with loopback for 127/8.
	return ip != network && ip != broadcast && gateway != network && gateway != broadcast
		&& gateway & mask == network && u32(0x7f000000) & mask != network
}

pub fn valid_static_mask(mask u32) bool {
	host_bits := ~mask
	return mask >= 0x80000000 && mask <= 0xfffffffc && host_bits & (host_bits + 1) == 0
}

// Require a usable IPv4 address and a different on-link default gateway.
// The selected stack supports a single broadcast subnet and gateway.
pub fn parse(value string) ?Profile {
	if value == 'dhcp' { return Profile{} }
	mut cursor := 0
	ip := address(value, mut cursor)?
	if cursor == value.len || value[cursor] != `/` { return none }
	cursor++
	prefix := int(decimal(value, mut cursor, 30)?)
	if prefix == 0 || cursor == value.len || value[cursor] != `,` { return none }
	cursor++
	gateway := address(value, mut cursor)?
	profile := Profile{ mode: .static_address, address: ip, prefix: prefix, gateway: gateway }
	if cursor != value.len || !valid_gateway(ip, profile.mask(), gateway) { return none }
	return profile
}

fn space(c u8) bool {
	return c == ` ` || c == `\t` || c == `\r` || c == `\n`
}

// Read the entire command line so a second option cannot silently win.
// Views into the input are borrowed. Kernel boot parsing needs no allocations.
pub fn boot_profile(cmdline string) Profile {
	mut start := 0
	mut found := false
	mut profile := Profile{}
	for index in 0 .. cmdline.len + 1 {
		if index < cmdline.len && !space(cmdline[index]) { continue }
		length := index - start
		if length >= option.len - 1 {
			token := unsafe { tos(cmdline.str + start, length) }
			if token == 'vinix.ipv4' || token.starts_with(option) {
				if found || length <= option.len { return Profile{ mode: .invalid } }
				value := unsafe { tos(token.str + option.len, length - option.len) }
				profile = parse(value) or { return Profile{ mode: .invalid } }
				found = true
			}
		}
		start = index + 1
	}
	return profile
}
