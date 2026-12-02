// SPDX-License-Identifier: GPL-2.0-or-later
module ovmfboot

import encoding.hex
import hash.crc32

const image_bytes = 528 * 1024
const variable_region_end = 256 * 1024
const ftw_offset = variable_region_end + 4096
const store_header_bytes = 28
const record_header_bytes = 60
const firmware_guid = '8d2bf1ff96768b4ca9852747075b4f50'
const store_guid = '782cf3aa7b949a43a1802e144ec37792'
const ftw_guid = '2b29589e687c7d49a0ce6500fd9f1b95'
const global_guid = '61dfe48bca93d211aa0d00e098032b8c'
const vinix_loader = '\\efi\\boot\\bootx64.efi'

struct Variables {
mut:
	order     []u8
	order_at  int
	boots     map[u16][]u8
	append_at int
}

fn le16(data []u8, offset int) u16 {
	return u16(data[offset]) | (u16(data[offset + 1]) << 8)
}

fn le(data []u8, offset int, width int) u64 {
	mut value := u64(0)
	for i in 0 .. width {
		value |= u64(data[offset + i]) << (i * 8)
	}
	return value
}

fn put_le(mut data []u8, offset int, width int, value u64) {
	for i in 0 .. width {
		data[offset + i] = u8(value >> (i * 8))
	}
}

fn align4(offset int) int {
	return (offset + 3) & ~3
}

fn wide(text string) []u8 {
	mut data := []u8{len: (text.len + 1) * 2}
	for i, byte in text {
		data[i * 2] = byte
	}
	return data
}

fn ascii(data []u8) ?string {
	if data.len < 2 || data.len % 2 != 0 || le16(data, data.len - 2) != 0 {
		return none
	}
	mut value := []u8{cap: data.len / 2 - 1}
	for at := 0; at < data.len - 2; at += 2 {
		unit := le16(data, at)
		if unit == 0 || unit > 0x7f {
			return none
		}
		value << u8(unit)
	}
	return value.bytestr()
}

fn normalize_uuid(value string) !string {
	if value.len != 36 || value[8] != `-` || value[13] != `-`
		|| value[18] != `-` || value[23] != `-` {
		return error('expected a GPT partition UUID')
	}
	digits := value.replace('-', '')
	bytes := hex.decode(digits) or { return error('expected a GPT partition UUID') }
	if bytes.len != 16 || bytes.all(it == 0) {
		return error('expected a nonzero GPT partition UUID')
	}
	return value.to_lower()
}

fn partition_uuid(signature []u8) string {
	raw := [signature[3], signature[2], signature[1], signature[0], signature[5], signature[4],
		signature[7], signature[6], ...signature[8..]].hex()
	return '${raw[..8]}-${raw[8..12]}-${raw[12..16]}-${raw[16..20]}-${raw[20..]}'
}

// Support short-form paths and ordinary hardware prefixes before the GPT node.
// The partition signature identifies the ESP regardless of the option label.
fn esp_uuid(option []u8) ?string {
	if option.len < 8 || le(option, 0, 4) & 0x1f01 != 1 {
		return none
	}
	length := int(le16(option, 4))
	mut start := 6
	for start + 2 <= option.len && le16(option, start) != 0 {
		start += 2
	}
	start += 2
	if length < 52 || start + length > option.len {
		return none
	}
	end := start + length
	for start + 4 <= end && option[start] >= 1 && option[start] <= 3 {
		node := int(le16(option, start + 2))
		if node < 4 || start + node > end {
			return none
		}
		start += node
	}
	if end - start < 52 {
		return none
	}
	path := option[start..end]
	path_end := path.len - 4
	if path[..4] != [u8(4), 1, 42, 0] || le(path, 4, 4) == 0
		|| le(path, 8, 8) == 0 || le(path, 16, 8) == 0 || path[40] != 2 || path[41] != 2
		|| path[42] != 4 || path[43] != 4
		|| path[path_end..] != [u8(0x7f), 0xff, 4, 0]
		|| int(le16(path, 44)) != path_end - 42 {
		return none
	}
	loader := ascii(path[46..path_end])?
	if loader.to_lower() != vinix_loader {
		return none
	}
	return partition_uuid(path[24..40])
}

fn boot_id(name string) ?u16 {
	if name.len != 8 || !name.starts_with('Boot') {
		return none
	}
	value := name[4..]
	if !value.bytes().all((it >= `0` && it <= `9`) || (it >= `A` && it <= `F`)) {
		return none
	}
	bytes := hex.decode(value) or { return none }
	return (u16(bytes[0]) << 8) | u16(bytes[1])
}

fn store_start(image []u8) !int {
	if image.len != image_bytes || image[16..32].hex() != firmware_guid
		|| image[40..44].bytestr() != '_FVH' || le(image, 32, 8) != image_bytes
		|| le(image, 44, 4) & 0x800 == 0 || image[55] != 2 {
		return error('expected a 528 KiB x86 OVMF variable firmware volume')
	}
	header := int(le16(image, 48))
	if header < 56 || header % 2 != 0 || header + store_header_bytes > variable_region_end
		|| image[header..header + 16].hex() != store_guid
		|| le(image, header + 16, 4) != u64(variable_region_end - header)
		|| image[header + 20] != 0x5a || image[header + 21] != 0xfe {
		return error('expected a healthy authenticated-format OVMF variable store')
	}
	mut checksum := u16(0)
	for at := 0; at < header; at += 2 {
		checksum += le16(image, at)
	}
	if checksum != 0 {
		return error('OVMF firmware volume header checksum differs')
	}
	if image[ftw_offset..ftw_offset + 16].hex() != ftw_guid
		|| le(image, ftw_offset + 20, 4) != 0xfffffffe
		|| le(image, ftw_offset + 24, 8) != 4096 - 32
		|| image[ftw_offset + 32..].any(it != 0xff) {
		return error('expected an idle OVMF fault-tolerant write queue')
	}
	// EDK II computes the header CRC with the CRC and state bytes erased.
	crc_header := [...image[ftw_offset..ftw_offset + 16], ...[]u8{len: 8, init: 0xff},
		...image[ftw_offset + 24..ftw_offset + 32]]
	if crc32.sum(crc_header) != u32(le(image, ftw_offset + 16, 4)) {
		return error('OVMF fault-tolerant write header checksum differs')
	}
	return align4(header + store_header_bytes)
}

fn read_variables(image []u8) !Variables {
	mut at := store_start(image)!
	mut variables := Variables{}
	mut indications := false
	for at + record_header_bytes <= variable_region_end && le16(image, at) != 0xffff {
		if le16(image, at) != 0x55aa {
			return error('invalid firmware variable record')
		}
		state := image[at + 2]
		// A partial add or delete requires firmware recovery before an offline edit.
		if state != 0x3f && state != 0x3c && state != 0x3d {
			return error('incomplete firmware variable transaction')
		}
		names := int(le(image, at + 36, 4))
		size := int(le(image, at + 40, 4))
		start := at + record_header_bytes
		available := variable_region_end - start
		if names < 2 || names % 2 != 0 || names > available || size < 0
			|| size > available - names || le16(image, start + names - 2) != 0 {
			return error('invalid firmware variable record bounds')
		}
		vendor := image[at + 44..start].hex()
		attributes := le(image, at + 4, 4)
		at = align4(start + names + size)
		if state != 0x3f || vendor != global_guid {
			continue
		}
		name := ascii(image[start..start + names]) or { continue }
		data := image[start + names..start + names + size]
		match name {
			'BootNext' { return error('firmware already has a pending BootNext') }
			'BootOrder' {
				if attributes != 7 || variables.order.len != 0 || data.len < 2 || data.len % 2 != 0 {
					return error('invalid or duplicate BootOrder')
				}
				variables.order = data
				variables.order_at = start - record_header_bytes
			}
			'OsIndications' {
				if attributes != 7 || indications || data.len != 8 || le(data, 0, 8) != 0 {
					return error('firmware already has pending OS indications')
				}
				indications = true
			}
			else {
				id := boot_id(name) or { continue }
				if attributes != 7 || id in variables.boots {
					return error('invalid or duplicate boot option ${name}')
				}
				variables.boots[id] = data
			}
		}
	}
	if image[at..variable_region_end].any(it != 0xff) {
		return error('firmware variable tail is not erased')
	}
	variables.append_at = at
	return variables
}

fn boot_next(id u16) []u8 {
	return boot_variable('BootNext', [id])
}

fn boot_variable(variable string, options []u16) []u8 {
	name := wide(variable)
	data_size := options.len * 2
	mut record := []u8{len: align4(record_header_bytes + name.len + data_size), init: 0xff}
	for i in 0 .. record_header_bytes {
		record[i] = 0
	}
	put_le(mut record, 0, 2, 0x55aa)
	record[2] = 0x3f
	record[4] = 7
	put_le(mut record, 36, 4, u64(name.len))
	put_le(mut record, 40, 4, u64(data_size))
	for i, byte in hex.decode(global_guid) or { panic(err) } {
		record[44 + i] = byte
	}
	for i, byte in name {
		record[record_header_bytes + i] = byte
	}
	for i, option in options {
		put_le(mut record, record_header_bytes + name.len + i * 2, 2, option)
	}
	return record
}
