// SPDX-License-Identifier: GPL-2.0-or-later
module limineprovenance

import crypto.sha256
import json2
import os

fn restore_tmpdir(previous ?string) {
	if value := previous {
		os.setenv('TMPDIR', value, true)
	} else {
		os.unsetenv('TMPDIR')
	}
}

fn test_workspace_uses_explicit_tmpdir_and_refuses_invalid_paths() ! {
	root := workspace()!
	defer { os.rmdir_all(root) or {} }
	scratch := os.join_path(root, 'Limine scratch')
	os.mkdir(scratch)!
	previous := os.getenv_opt('TMPDIR')
	defer { restore_tmpdir(previous) }
	assert os.setenv('TMPDIR', scratch, true) == 0
	first := workspace()!
	second := workspace()!
	assert os.dir(first) == scratch && os.dir(second) == scratch
	assert first != second
	assert os.lstat(first)!.mode & 0o777 == 0o700
	assert os.lstat(second)!.mode & 0o777 == 0o700

	regular_file := os.join_path(root, 'regular-file')
	os.write_file(regular_file, 'no directory here')!
	for invalid in [os.join_path(root, 'missing'), regular_file] {
		assert os.setenv('TMPDIR', invalid, true) == 0
		if unexpected := workspace() {
			os.rmdir(unexpected)!
			assert false, 'invalid TMPDIR unexpectedly accepted'
		} else {
			assert err.msg().contains('cannot create Limine provenance workspace in ${invalid}')
		}
	}
}

fn test_stage_cleans_selected_workspace_after_success_and_member_refusal() ! {
	root := workspace()!
	defer { os.rmdir_all(root) or {} }
	scratch := os.join_path(root, 'Limine scratch')
	iso := os.join_path(root, 'iso')
	source := os.join_path(root, 'limine-binary')
	os.mkdir(scratch)!
	os.mkdir(source)!
	os.mkdir_all(iso + '/boot')!
	os.mkdir_all(iso + '/EFI/BOOT')!
	for index, path in member_paths('x86_64')! {
		data := []u8{len: 128, init: u8(index)}
		os.write_file_array(os.join_path(source, archive_member(path)), data)!
		if path !in [license_path, notices_path] {
			os.write_file_array(iso + path, data)!
		}
	}
	archive := os.join_path(root, 'limine.tar.gz')
	mut tar := os.new_process(os.find_abs_path_of_executable('tar')!)
	defer { tar.close() }
	tar.set_args(['--format=ustar', '-czf', archive, '-C', root, 'limine-binary'])
	tar.run()
	tar.wait()
	assert tar.code == 0
	archive_hash := sha256.sum(os.read_bytes(archive)!).hex()
	previous := os.getenv_opt('TMPDIR')
	defer { restore_tmpdir(previous) }
	assert os.setenv('TMPDIR', scratch, true) == 0
	stage(iso, 'x86_64', '12.9.3', archive, archive_hash, 'b'.repeat(64), '', '')!
	receipt := parse(os.read_file(iso + receipt_path)!, 'x86_64')!
	assert receipt.binary_archive.sha256 == archive_hash
	assert os.read_bytes(iso + license_path)! == os.read_bytes(os.join_path(source, 'LICENSE'))!
	assert os.ls(scratch)!.len == 0

	os.rm(iso + receipt_path)!
	os.write_file(iso + amd_efi_path, 'changed staged loader')!
	if _ := stage(iso, 'x86_64', '12.9.3', archive, archive_hash, 'b'.repeat(64), '', '') {
		assert false, 'a changed staged loader was accepted'
	} else {
		assert err.msg().contains('staged Limine input differs from pinned archive')
	}
	assert !os.exists(iso + receipt_path)
	assert os.ls(scratch)!.len == 0
}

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
