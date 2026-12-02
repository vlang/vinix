// SPDX-License-Identifier: GPL-2.0-or-later
module limineprovenance

import json2
import os

fn test_receipt_binds_files_and_accepts_only_boot_info_table_change() {
	root := workspace()!
	defer { os.rmdir_all(root) or {} }
	mut members := []Artifact{}
	for index, path in member_paths('x86_64')! {
		data := []u8{len: 128, init: u8(index)}
		members << measured(path, data)!
		os.write_file_array(os.join_path(root, os.file_name(path)), data)!
	}
	receipt := Receipt{
		architecture:     'x86_64'
		version:          '12.9.3'
		license:          'BSD-2-Clause'
		binary_archive:   InputArchive{binary_url('12.9.3'), 'a'.repeat(64)}
		upstream_sources: InputArchive{source_url('12.9.3'), 'b'.repeat(64)}
		efi_origin:       'upstream-binary'
		members:          members
	}
	content := json2.encode(receipt) + '\n'
	baseline := match_image(content, 'x86_64', root)!
	assert baseline.iso_members.len == 6
	if _ := parse(content, 'aarch64') {
		assert false
	}
	if _ := parse(' ' + content, 'x86_64') {
		assert false
	}
	if _ := parse(content.replace(amd_efi_path, '/../../unexpected'), 'x86_64') {
		assert false
	}

	bios_cd := os.join_path(root, os.file_name(optical_bios_path))
	mut image := os.read_bytes(bios_cd)!
	image[8] ^= 0xff
	image[63] ^= 0xff
	os.write_file_array(bios_cd, image)!
	patched := match_image(content, 'x86_64', root)!
	assert patched.iso_members[1].sha256 != baseline.iso_members[1].sha256
	image[64] ^= 0xff
	os.write_file_array(bios_cd, image)!
	if _ := match_image(content, 'x86_64', root) {
		assert false
	}
}
