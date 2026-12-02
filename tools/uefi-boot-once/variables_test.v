// SPDX-License-Identifier: GPL-2.0-or-later
module main

import encoding.hex
import os
import rand

const current_uuid = '543210ab-9012-ab34-cd56-789012345678'
const alternate_uuid = '543210ab-9012-ab34-cd56-789012345679'
const firmware_header_size = 72

fn copy_bytes(mut target []u8, offset int, value []u8) {
	for i, byte in value {
		target[offset + i] = byte
	}
}

fn fixture_image() []u8 {
	mut image := []u8{len: image_bytes, init: 0xff}
	copy_bytes(mut image, 0, []u8{len: firmware_header_size + store_header_bytes})
	copy_bytes(mut image, 16, hex.decode(firmware_guid) or { panic(err) })
	put_le(mut image, 32, 8, image_bytes)
	copy_bytes(mut image, 40, '_FVH'.bytes())
	put_le(mut image, 44, 4, 0x800)
	put_le(mut image, 48, 2, firmware_header_size)
	image[55] = 2
	mut checksum := u16(0)
	for at := 0; at < firmware_header_size; at += 2 {
		checksum += le16(image, at)
	}
	put_le(mut image, 50, 2, u16(0) - checksum)
	copy_bytes(mut image, firmware_header_size, hex.decode(store_guid) or { panic(err) })
	put_le(mut image, firmware_header_size + 16, 4, variable_region_end - firmware_header_size)
	image[firmware_header_size + 20] = 0x5a
	image[firmware_header_size + 21] = 0xfe
	copy_bytes(mut image, ftw_offset, hex.decode(ftw_guid) or { panic(err) })
	put_le(mut image, ftw_offset + 16, 4, 0x642caf2c)
	image[ftw_offset + 20] = 0xfe
	put_le(mut image, ftw_offset + 24, 8, 4096 - 32)
	return image
}

fn fixture_record(name string, data []u8) []u8 {
	label := wide(name)
	mut header := []u8{len: record_header_bytes}
	put_le(mut header, 0, 2, 0x55aa)
	header[2] = 0x3f
	header[4] = 7
	put_le(mut header, 36, 4, u64(label.len))
	put_le(mut header, 40, 4, u64(data.len))
	copy_bytes(mut header, 44, hex.decode(global_guid) or { panic(err) })
	used := header.len + label.len + data.len
	return [...header, ...label, ...data, ...[]u8{len: align4(used) - used, init: 0xff}]
}

fn fixture_option(last u8, attributes u8) []u8 {
	// PCI node followed by a GPT hard drive and the Vinix fallback loader.
	mut disk := []u8{len: 42}
	copy_bytes(mut disk, 0, [u8(4), 1, 42, 0])
	put_le(mut disk, 4, 4, 2)
	put_le(mut disk, 8, 8, 2048)
	put_le(mut disk, 16, 8, 131072)
	guid := hex.decode('ab103254129034abcd56789012345600') or { panic(err) }
	copy_bytes(mut disk, 24, guid)
	disk[39] = last
	disk[40] = 2
	disk[41] = 2
	loader := wide('\\EFI\\BOOT\\BOOTX64.EFI')
	hardware := [u8(1), 1, 6, 0, 0, 6]
	path := [...hardware, ...disk, u8(4), 4, u8(4 + loader.len), 0, ...loader, u8(0x7f), 0xff,
		4, 0]
	return [attributes, 0, 0, 0, u8(path.len), 0, ...wide('Vinix'), ...path]
}

fn healthy_options(candidate_flags u8) []u8 {
	mut image := fixture_image()
	mut at := firmware_header_size + store_header_bytes
	for row in [
		fixture_record('Boot0001', fixture_option(0x78, 1)),
		fixture_record('Boot000A', fixture_option(0x79, candidate_flags)),
		fixture_record('BootOrder', [u8(1), 0, 10, 0]),
	] {
		copy_bytes(mut image, at, row)
		at += row.len
	}
	return image
}

fn refuse_review(image []u8, current string, next string, expected string) {
	review(image, current, next) or {
		assert err.msg().contains(expected)
		return
	}
	assert false, 'expected ${expected}'
}

fn test_staging_appends_only_bootnext() {
	source_data := healthy_options(1)
	plan, at := review(source_data, current_uuid.to_upper(), alternate_uuid)!
	assert plan.selection.current_esp == current_uuid
	assert plan.selection.next_option == 10
	assert plan.selection.boot_order == [u16(1), 10]
	dir := os.join_path(os.temp_dir(), 'vinix-uefi-' + rand.uuid_v4())
	os.mkdir(dir, mode: 0o700)!
	defer { os.rmdir_all(dir) or {} }
	input := os.join_path(dir, 'original.fd')
	output := os.join_path(dir, 'candidate.fd')
	os.write_file_array(input, source_data)!
	stage(plan.fingerprint, input, current_uuid, alternate_uuid, output)!
	staged := read_image(output)!
	expected := fixture_record('BootNext', [u8(10), 0])
	assert staged[..at] == source_data[..at]
	assert staged[at..at + expected.len] == expected
	assert staged[at + expected.len..] == source_data[at + expected.len..]
	assert read_image(input)! == source_data
	refuse_review(staged, current_uuid, alternate_uuid, 'pending BootNext')
}

fn test_changed_source_snapshot_is_refused() {
	mut image := healthy_options(1)
	plan, _ := review(image, current_uuid, alternate_uuid)!
	image[variable_region_end] = 0xfe
	changed, _ := review(image, current_uuid, alternate_uuid)!
	assert changed.fingerprint != plan.fingerprint
}

fn test_invalid_or_ambiguous_selection_is_refused() {
	mut image := healthy_options(0)
	refuse_review(image, current_uuid, alternate_uuid, 'exactly one enabled')
	image = healthy_options(1)
	refuse_review(image, alternate_uuid, current_uuid, 'names a different EFI partition')
	_, at := review(image, current_uuid, alternate_uuid)!
	copy_bytes(mut image, at, fixture_record('Boot0010', fixture_option(0x79, 1)))
	refuse_review(image, current_uuid, alternate_uuid, 'exactly one enabled')
}

fn test_malformed_record_and_interrupted_firmware_writes_are_refused() {
	mut image := healthy_options(1)
	image[ftw_offset + 32] = 0xfe
	refuse_review(image, current_uuid, alternate_uuid, 'fault-tolerant write queue')
	image[ftw_offset + 32] = 0xff
	at := firmware_header_size + store_header_bytes
	image[at + 2] = 0x3e
	refuse_review(image, current_uuid, alternate_uuid, 'incomplete firmware variable transaction')
	image[at + 2] = 0x3f
	put_le(mut image, at + 40, 4, 0xffffffff)
	refuse_review(image, current_uuid, alternate_uuid, 'record bounds')
}
