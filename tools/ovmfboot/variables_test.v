// SPDX-License-Identifier: GPL-2.0-or-later
module ovmfboot

import crypto.sha256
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
	return options_with_order(candidate_flags, [u8(1), 0, 10, 0])
}

fn options_with_order(candidate_flags u8, order []u8) []u8 {
	mut image := fixture_image()
	mut at := firmware_header_size + store_header_bytes
	for row in [
		fixture_record('Boot0001', fixture_option(0x78, 1)),
		fixture_record('Boot000A', fixture_option(0x79, candidate_flags)),
		fixture_record('BootOrder', order),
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

fn test_promotion_replaces_only_boot_order_and_keeps_the_old_default() ! {
	image := options_with_order(1, [u8(1), 0, 42, 0, 10, 0, 0, 0])
	legacy, at := review(image, current_uuid, alternate_uuid)!
	plan := plan_promotion(image, current_uuid.to_upper(), alternate_uuid)!
	assert plan.review.selection.operation == 'promote'
	assert plan.review.selection.source_sha256 == legacy.selection.source_sha256
	assert plan.review.selection.current_esp == current_uuid
	assert plan.review.selection.next_esp == alternate_uuid
	assert plan.review.selection.boot_order == [u16(1), 42, 10, 0]
	assert plan.review.selection.proposed_boot_order == [u16(10), 1, 42, 0]
	assert plan.review.selection.next_option == 10
	assert plan.review.fingerprint != legacy.fingerprint
	assert plan.review.fingerprint == plan_promotion(image, current_uuid, alternate_uuid)!.review.fingerprint

	dir := os.join_path(os.temp_dir(), 'vinix-uefi-promotion-' + rand.uuid_v4())
	os.mkdir(dir, mode: 0o700)!
	defer { os.rmdir_all(dir) or {} }
	input := os.join_path(dir, 'original.fd')
	output := os.join_path(dir, 'promoted.fd')
	os.write_file_array(input, image)!
	stage_promotion(plan.review.fingerprint, input, current_uuid, alternate_uuid, output)!
	assert os.stat(output)!.mode & 0o777 == 0o600
	promoted := read_image(output)!
	retired := read_variables(image)!.order_at + 2
	replacement := fixture_record('BootOrder', [u8(10), 0, 1, 0, 42, 0, 0, 0])
	assert promoted[..retired] == image[..retired]
	assert image[retired] == 0x3f && promoted[retired] == 0x3c
	assert promoted[retired + 1..at] == image[retired + 1..at]
	assert promoted[at..at + replacement.len] == replacement
	assert promoted[at + replacement.len..] == image[at + replacement.len..]
	assert read_image(input)! == image
	reversed := plan_promotion(promoted, alternate_uuid, current_uuid)!
	assert reversed.review.selection.proposed_boot_order == [u16(1), 10, 42, 0]
}

fn refuse_promotion(image []u8, expected string) {
	plan_promotion(image, current_uuid, alternate_uuid) or {
		assert err.msg().contains(expected)
		return
	}
	assert false, 'expected ${expected}'
}

fn test_promotion_refuses_missing_duplicate_or_pending_entries() ! {
	refuse_promotion(options_with_order(1, [u8(1), 0]), 'missing from BootOrder')
	refuse_promotion(options_with_order(1, [u8(1), 0, 10, 0, 10, 0]), 'duplicate boot option')
	refuse_promotion(options_with_order(1, [u8(1), 0, 2, 0, 2, 0, 10, 0]), 'duplicate boot option')
	mut image := healthy_options(1)
	_, at := review(image, current_uuid, alternate_uuid)!
	copy_bytes(mut image, at, fixture_record('Boot0010', fixture_option(0x79, 1)))
	refuse_promotion(image, 'exactly one enabled')
	copy_bytes(mut image, at, []u8{len: variable_region_end - at, init: 0xff})
	copy_bytes(mut image, at, fixture_record('BootNext', [u8(10), 0]))
	refuse_promotion(image, 'pending BootNext')
	image[ftw_offset + 32] = 0xfe
	refuse_promotion(image, 'fault-tolerant write queue')
}

fn test_promotion_requires_space_for_a_complete_replacement() ! {
	mut image := healthy_options(1)
	_, at := review(image, current_uuid, alternate_uuid)!
	name := 'Scratch'
	data_size := variable_region_end - at - record_header_bytes - wide(name).len - boot_next(10).len
	copy_bytes(mut image, at, fixture_record(name, []u8{len: data_size}))
	_, _ := review(image, current_uuid, alternate_uuid)!
	refuse_promotion(image, 'no space for a replacement BootOrder')
}

fn test_promotion_refuses_stale_or_wrong_operation_approval_and_never_replaces_output() ! {
	mut image := healthy_options(1)
	legacy, _ := review(image, current_uuid, alternate_uuid)!
	plan := plan_promotion(image, current_uuid, alternate_uuid)!
	dir := os.join_path(os.temp_dir(), 'vinix-uefi-promotion-' + rand.uuid_v4())
	os.mkdir(dir, mode: 0o700)!
	defer { os.rmdir_all(dir) or {} }
	input := os.join_path(dir, 'original.fd')
	output := os.join_path(dir, 'promoted.fd')
	os.write_file_array(input, image)!
	stage_promotion(legacy.fingerprint, input, current_uuid, alternate_uuid, output) or {
		assert err.msg().contains('differs from review')
	}
	assert !os.exists(output)
	image[variable_region_end] = 0xfe
	os.write_file_array(input, image)!
	stage_promotion(plan.review.fingerprint, input, current_uuid, alternate_uuid, output) or {
		assert err.msg().contains('differs from review')
	}
	assert !os.exists(output)
	os.write_file(output, 'keep me')!
	current := plan_promotion(image, current_uuid, alternate_uuid)!
	stage_promotion(current.review.fingerprint, input, current_uuid, alternate_uuid, output) or {
		assert err.msg().contains('output path already exists')
	}
	assert os.read_file(output)! == 'keep me'
}

fn test_firmware_templates_select_prepare_and_restore() ! {
	work := os.join_path(os.temp_dir(), 'vinix-template-' + rand.uuid_v4())
	os.mkdir(work, mode: 0o700)!
	defer { os.rmdir_all(work) or {} }
	bank := os.join_path(work, 'bank')
	os.mkdir(bank, mode: 0o700)!
	original := os.join_path(work, 'original.fd')
	promoted := os.join_path(work, 'promoted.fd')
	data := options_with_order(1, [u8(1), 0, 42, 0, 10, 0, 0, 0])
	original_sha := sha256.hexhash(data.bytestr())
	os.write_file_array(original, data)!
	plan := review_promotion(original, current_uuid, alternate_uuid)!
	promotion := stage_promotion(plan.fingerprint, original, current_uuid, alternate_uuid, promoted)!
	if _ := selected_template(bank) { return error('reported a selection in an empty bank') }
	if _ := select_template(bank, 'none', original, original_sha, alternate_uuid) {
		return error('accepted a different default ESP')
	}
	first := select_template(bank, 'none', original, original_sha, current_uuid)!
	assert first.previous_sha256 == ''
	assert first.selected == selected_template(bank)!
	assert os.stat(os.join_path(bank, first.selected.name))!.mode & 0o777 == 0o400

	if _ := select_template(bank, 'none', promoted, promotion.sha256, alternate_uuid) {
		return error('accepted a stale selection')
	}
	changed := select_template(bank, original_sha, promoted, promotion.sha256, alternate_uuid)!
	assert changed.previous_sha256 == original_sha
	assert changed.selected == selected_template(bank)!
	assert changed.selected.default_esp == alternate_uuid
	working := os.join_path(work, 'working.fd')
	if _ := prepare_template(bank, original_sha, working) { return error('copied a stale selection') }
	assert !os.exists(working)
	prepare_template(bank, promotion.sha256, working)!
	assert os.stat(working)!.mode & 0o777 == 0o600
	assert os.read_bytes(working)! == os.read_bytes(promoted)!
	if _ := prepare_template(bank, promotion.sha256, working) { return error('replaced a working image') }
	os.write_file(working, 'simulated firmware changes')!
	assert selected_template(bank)! == changed.selected

	retained := os.join_path(bank, first.selected.name)
	restored := select_template(bank, promotion.sha256, retained, original_sha, current_uuid)!
	assert restored.selected == first.selected
	assert restored.previous_sha256 == promotion.sha256
	assert os.read_bytes(retained)! == data
}

fn test_firmware_template_rejects_unsafe_selector_targets_and_busy_bank() ! {
	work := os.join_path(os.temp_dir(), 'vinix-template-safety-' + rand.uuid_v4())
	os.mkdir(work, mode: 0o700)!
	defer { os.rmdir_all(work) or {} }
	bank := os.join_path(work, 'bank')
	os.mkdir(bank, mode: 0o700)!
	source := os.join_path(work, 'original.fd')
	data := options_with_order(1, [u8(1), 0, 42, 0, 10, 0, 0, 0])
	sha := sha256.hexhash(data.bytestr())
	os.write_file_array(source, data)!
	selector := os.join_path(bank, template_link_name)
	os.symlink(source, selector)!
	if _ := select_template(bank, 'none', source, sha, current_uuid) {
		return error('accepted a selector outside its bank')
	}
	os.rm(selector)!
	os.write_file(selector, 'keep this file')!
	if _ := select_template(bank, 'none', source, sha, current_uuid) {
		return error('accepted a regular selector file')
	}
	assert os.read_file(selector)! == 'keep this file'
	os.rm(selector)!
	busy := open_template_bank(bank, C.LOCK_EX)!
	defer { C.close(busy.fd) }
	if _ := select_template(bank, 'none', source, sha, current_uuid) {
		return error('accepted a concurrent selection against a locked bank')
	}
	assert os.ls(bank)!.len == 0
}

fn test_firmware_template_detects_modified_archives() ! {
	work := os.join_path(os.temp_dir(), 'vinix-template-replaced-' + rand.uuid_v4())
	os.mkdir(work, mode: 0o700)!
	defer { os.rmdir_all(work) or {} }
	bank := os.join_path(work, 'bank')
	os.mkdir(bank, mode: 0o700)!
	source := os.join_path(work, 'source.fd')
	mut data := options_with_order(1, [u8(1), 0, 42, 0, 10, 0, 0, 0])
	sha := sha256.hexhash(data.bytestr())
	os.write_file_array(source, data)!
	selected := select_template(bank, 'none', source, sha, current_uuid)!
	retained := os.join_path(bank, selected.selected.name)
	os.chmod(retained, 0o600)!
	data[variable_region_end] ^= 1
	os.write_file_array(retained, data)!
	os.chmod(retained, 0o400)!
	output := os.join_path(work, 'copy.fd')
	if _ := prepare_template(bank, sha, output) { return error('copied a changed selected template') }
	if _ := select_template(bank, sha, source, sha, current_uuid) {
		return error('reused an existing generation with incorrect bytes')
	}
	assert !os.exists(output)
}

fn test_pending_template_promotion_rechecks_selection_and_uses_reviewed_bytes() ! {
	work := os.join_path(os.temp_dir(), 'vinix-template-promote-' + rand.uuid_v4())
	os.mkdir(work, mode: 0o700)!
	defer { os.rmdir_all(work) or {} }
	bank := os.join_path(work, 'bank')
	os.mkdir(bank, mode: 0o700)!
	source := os.join_path(work, 'source.fd')
	mut data := options_with_order(1, [u8(1), 0, 42, 0, 10, 0, 0, 0])
	sha := sha256.hexhash(data.bytestr())
	os.write_file_array(source, data)!
	plan := review_promotion(source, current_uuid, alternate_uuid)!
	select_template(bank, 'none', source, sha, current_uuid)!
	original := begin_template_promotion(bank, sha, plan.fingerprint, current_uuid, alternate_uuid)!

	data[variable_region_end] ^= 1
	replacement := os.join_path(work, 'replacement.fd')
	replacement_sha := sha256.hexhash(data.bytestr())
	os.write_file_array(replacement, data)!
	select_template(bank, sha, replacement, replacement_sha, current_uuid)!
	if _, _ := original.commit() { return error('overwrote a later template selection') }
	assert selected_template(bank)!.sha256 == replacement_sha

	select_template(bank, replacement_sha, source, sha, current_uuid)!
	pending := begin_template_promotion(bank, sha, plan.fingerprint, current_uuid, alternate_uuid)!
	expected := os.join_path(work, 'expected.fd')
	reference := stage_promotion(plan.fingerprint, source, current_uuid, alternate_uuid, expected)!
	staged, selected := pending.commit()!
	assert staged.sha256 == reference.sha256
	assert selected.selected == selected_template(bank)!
	assert selected.selected.default_esp == alternate_uuid
	assert selected.previous_sha256 == sha
	assert os.read_bytes(os.join_path(bank, selected.selected.name))! == os.read_bytes(expected)!
	assert os.read_bytes(os.join_path(bank, template_name(sha)))! == os.read_bytes(source)!
}
