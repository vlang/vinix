// SPDX-License-Identifier: GPL-2.0-or-later
module main

struct Mapping {
	start      u64
	end        u64
	offset     u64
	major      u64
	minor      u64
	inode      u64
	executable bool
	path       string
}

fn (mapping Mapping) file_backed() bool {
	return mapping.executable && mapping.inode != 0 && mapping.path.starts_with('/')
		&& !mapping.path.ends_with(' (deleted)')
}

fn separator(byte u8) bool { return byte == ` ` || byte == `\t` }

fn decimal_value(text string) !u64 {
	if text.len < 1 || text.len > 20 { return error('invalid mapping inode') }
	mut value := u64(0)
	for byte in text {
		if byte < `0` || byte > `9` { return error('invalid mapping inode') }
		digit := u64(byte - `0`)
		if value > (~u64(0) - digit) / 10 { return error('invalid mapping inode') }
		value = value * 10 + digit
	}
	return value
}

fn parse_mapping(line string) !Mapping {
	mut offset := 0
	mut fields := [5]string{}
	for i in 0 .. fields.len {
		for offset < line.len && separator(line[offset]) { offset++ }
		start := offset
		for offset < line.len && !separator(line[offset]) { offset++ }
		if start == offset { return error('incomplete mapping record') }
		fields[i] = line[start..offset]
	}
	for offset < line.len && separator(line[offset]) { offset++ }
	range := fields[0].split('-')
	dev := fields[3].split(':')
	perms := fields[1]
	if range.len != 2 || dev.len != 2 || perms.len != 4 || perms[0] !in [`r`, `-`]
		|| perms[1] !in [`w`, `-`] || perms[2] !in [`x`, `-`] || perms[3] !in [`s`, `p`] {
		return error('invalid mapping record')
	}
	start := hex_value(range[0])!
	end := hex_value(range[1])!
	file_offset := hex_value(fields[2])!
	if end <= start || end - start - 1 > ~u64(0) - file_offset {
		return error('invalid mapping extent')
	}
	path := line[offset..]
	if path.bytes().any(it < 32 || it == 127) { return error('invalid mapping path') }
	return Mapping{
		start:      start
		end:        end
		offset:     file_offset
		major:      hex_value(dev[0])!
		minor:      hex_value(dev[1])!
		inode:      decimal_value(fields[4])!
		executable: perms[2] == `x`
		path:       path
	}
}

fn parse_maps(data string) ![]Mapping {
	if data.len == 0 || data[data.len - 1] != `\n` || data.contains('\x00') {
		return error('missing or truncated maps evidence')
	}
	mut mappings := []Mapping{}
	for line in data[..data.len - 1].split('\n') {
		mapping := parse_mapping(line)!
		if mappings.len > 0 && mapping.start < mappings.last().end {
			return error('overlapping or unordered maps evidence')
		}
		mappings << mapping
	}
	return mappings
}

fn mapping_index(mappings []Mapping, address u64) int {
	for i, mapping in mappings {
		if address < mapping.start { break }
		if address < mapping.end { return i }
	}
	return -1
}

fn check_artifact_mapping(mappings []Mapping, path string) ! {
	mut seen := false
	mut identity := Mapping{}
	for mapping in mappings {
		if !mapping.file_backed() || mapping.path != path { continue }
		if seen && (mapping.major != identity.major || mapping.minor != identity.minor
			|| mapping.inode != identity.inode) {
			return error('mapped object names multiple file identities')
		}
		seen = true
		identity = mapping
	}
	if !seen { return error('object has no matching executable file mapping') }
}
