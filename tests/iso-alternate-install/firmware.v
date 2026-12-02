// SPDX-License-Identifier: GPL-2.0-or-later
module main

import encoding.hex
import os

fn le(value u64, width int) []u8 {
	return []u8{len: width, init: u8(value >> (index * 8))}
}

fn wide(value string) []u8 {
	mut result := []u8{cap: (value.len + 1) * 2}
	for byte in value.bytes() { result << [byte, u8(0)] }
	result << [u8(0), 0]
	return result
}

fn guid_bytes(text string) ![]u8 {
	bytes := hex.decode(text.replace('-', ''))!
	if bytes.len != 16 { return error('expected an EFI GUID') }
	return [bytes[3], bytes[2], bytes[1], bytes[0], bytes[5], bytes[4], bytes[7], bytes[6],
		...bytes[8..]]
}

// EFI_LOAD_OPTION with a short form hard-drive device path and the loader's
// standard file path. OVMF expands the path against the actual attached disk.
fn boot_option(partition int, first i64, guid string) ![]u8 {
	loader := wide('\\EFI\\BOOT\\BOOTX64.EFI')
	mut path := [u8(4), 1, 42, 0]
	path << le(u64(partition), 4)
	path << le(u64(first), 8)
	path << le(u64(esp_sectors), 8)
	path << guid_bytes(guid)!
	path << [u8(2), 2, 4, 4] // GPT, GUID signature, media file path
	path << le(u64(loader.len + 4), 2)
	path << loader
	path << [u8(0x7f), 0xff, 4, 0]
	return [...le(1, 4), ...le(u64(path.len), 2), ...wide('Vinix fixture slot'), ...path]
}

// EDK II authenticated-format storage encodes even unauthenticated variables
// in 60-byte records, with attributes NV | BS | RT for boot manager entries.
fn record(name string, data []u8) ![]u8 {
	name_bytes := wide(name)
	mut result := [u8(0xaa), 0x55, 0x3f, 0, 7, 0, 0, 0]
	result << []u8{len: 28}
	result << le(u64(name_bytes.len), 4)
	result << le(u64(data.len), 4)
	result << guid_bytes('8be4df61-93ca-11d2-aa0d-00e098032b8c')!
	result << name_bytes
	result << data
	for result.len % 4 != 0 { result << u8(0xff) }
	return result
}

fn select_esp(template string, output string, partition int, first i64, guid string) ! {
	data := [...record('Boot0001', boot_option(partition, first, guid)!)!,
		...record('BootOrder', le(1, 2))!]
	write_options(template, output, data)!
}

fn select_esp_pair(template string, output string) ! {
	data := [...record('Boot0001', boot_option(2, old_esp, old_guid)!)!,
		...record('Boot0002', boot_option(6, next_esp, next_guid)!)!,
		...record('BootOrder', [u8(1), 0, 2, 0])!]
	write_options(template, output, data)!
}

fn write_options(template string, output string, data []u8) ! {
	mut image := os.read_bytes(template)!
	if image.len < 100 || image[40..44].bytestr() != '_FVH' {
		return error('expected an EDK II firmware variable volume')
	}
	header := int(image[48]) | (int(image[49]) << 8)
	if header < 56 || header + 28 > image.len
		|| image[header..header + 16] != guid_bytes('aaf32c78-947b-439a-a180-2e144ec37792')!
		|| image[header + 20] != 0x5a || image[header + 21] != 0xfe {
		return error('expected an empty authenticated-format EDK II variable store')
	}
	start := (header + 28 + 3) & ~3
	if start + data.len > image.len || image[start..start + data.len].any(it != 0xff) {
		return error('firmware variable template already contains data')
	}
	for index, byte in data { image[start + index] = byte }
	os.write_file_array(output, image)!
}
