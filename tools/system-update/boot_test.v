// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import json2
import os
import tools.sourcecommand
import trialboot

fn test_trial_boot_receipt_binds_each_regular_member() ! {
	digest := 'a'.repeat(64)
	challenge := 'b'.repeat(64)
	tag := 'iso-preview-2026-12-02'
	receipt := trialboot.Receipt{
		format:          1
		challenge:       challenge
		architecture:    'aarch64'
		release:         tag
		root:            'tmpfs'
		release_sha256:  digest
		image_id_sha256: digest
		init_sha256:     digest
	}
	members := [BootMember{trialboot.release_path, 'file', digest},
		BootMember{trialboot.image_id_path, 'file', digest},
		BootMember{trialboot.init_path, 'file', digest}]
	valid := json2.encode(BootInventory{BootInventoryImage{members}})
	verify_boot_receipt(receipt, challenge, 'aarch64', tag, valid)!
	for inconsistent in [trialboot.Receipt{ ...receipt, root: 'ext4' },
		trialboot.Receipt{ ...receipt, architecture: 'x86_64' },
		trialboot.Receipt{ ...receipt, release_sha256: 'c'.repeat(64) },
		trialboot.Receipt{ ...receipt, init_sha256: 'c'.repeat(64) }] {
		verify_boot_receipt(inconsistent, challenge, 'aarch64', tag, valid) or { continue }
		return error('accepted a mismatched trial boot measurement')
	}
	for inconsistent in [members[..2], [...members, members[0]],
		[members[0], members[1], BootMember{trialboot.init_path, 'symlink', digest}]] {
		inventory := json2.encode(BootInventory{BootInventoryImage{inconsistent}})
		verify_boot_receipt(receipt, challenge, 'aarch64', tag, inventory) or { continue }
		return error('accepted an incomplete or ambiguous signed measurement')
	}
	work := sourcecommand.temporary('vinix-trial-receipt')!
	defer { os.rmdir_all(work) or {} }
	path := os.join_path(work, 'receipt.json')
	os.write_file(path, receipt.encode() + '\n')!
	assert read_boot_receipt(path)! == receipt
	link := os.join_path(work, 'alias.json')
	os.symlink(path, link)!
	os.write_file(path, ' '.repeat(boot_receipt_limit + 1))!
	for rejected in [path, link, work] {
		read_boot_receipt(rejected) or { continue }
		return error('accepted an oversized or nonregular trial receipt')
	}
}

fn test_installed_boot_receipt_binds_slot_and_signed_source_marker() ! {
	digest := 'a'.repeat(64)
	challenge := 'b'.repeat(64)
	tag := 'iso-preview-2026-12-02'
	slot := trialboot.InstalledSlot{
		disk_guid: '01234567-89ab-cdef-0123-456789abcdef'
		esp_guid:  '20000000-0000-4000-8000-000000000001'
		root_guid: '30000000-0000-4000-8000-000000000001'
	}
	measurement := trialboot.Receipt{
		format:          1
		challenge:       challenge
		architecture:    'x86_64'
		release:         tag
		root:            'ext2'
		release_sha256:  digest
		image_id_sha256: digest
		init_sha256:     digest
	}
	receipt := trialboot.InstalledReceipt{measurement, slot}
	members := [BootMember{trialboot.release_path, 'file', digest},
		BootMember{trialboot.image_id_path, 'file', digest},
		BootMember{trialboot.init_path, 'file', digest}]
	inventory := json2.encode(BootInventory{BootInventoryImage{members}})
	verify_installed_receipt(receipt, challenge, slot.esp_guid, 'x86_64', tag, inventory)!
	for altered in [trialboot.InstalledReceipt{...receipt, slot: trialboot.InstalledSlot{
		...slot, esp_guid: slot.root_guid
	}}, trialboot.InstalledReceipt{...receipt, measurement: trialboot.Receipt{...measurement, root: 'tmpfs'}},
		trialboot.InstalledReceipt{...receipt, measurement: trialboot.Receipt{
			...measurement, image_id_sha256: 'c'.repeat(64)
		}}] {
		verify_installed_receipt(altered, challenge, slot.esp_guid, 'x86_64', tag, inventory) or { continue }
		return error('accepted a mismatched installed boot measurement')
	}
	previous := '11111111-2222-4333-8444-555555555555'
	current := '66666666-7777-4888-9999-aaaaaaaaaaaa'
	ready := trialboot.InstalledReadyReceipt{
		format:    1
		installed: receipt
		boot_id:   current
		condition: trialboot.desktop_ready_condition
	}
	verify_ready_boot(ready, previous)!
	for invalid in [trialboot.InstalledReadyReceipt{...ready, boot_id: previous},
		trialboot.InstalledReadyReceipt{...ready, boot_id: current.to_upper()},
		trialboot.InstalledReadyReceipt{...ready, format: 2},
		trialboot.InstalledReadyReceipt{...ready, condition: 'boot-started'}] {
		verify_ready_boot(invalid, previous) or { continue }
		return error('accepted invalid or earlier readiness evidence')
	}
	if _ := verify_ready_boot(ready, '') { return error('accepted a missing baseline boot UUID') }
	exercise_installed_health_binding(ready)!
}

fn exercise_installed_health_binding(ready trialboot.InstalledReadyReceipt) ! {
	challenge := 'c'.repeat(64)
	receipt := diagnosticlog.DesktopHealthReceipt{1, challenge, ready.boot_id, 'responsive'}
	verify_installed_health(receipt, ready, challenge)!
	for invalid in [diagnosticlog.DesktopHealthReceipt{...receipt, format: 2},
		diagnosticlog.DesktopHealthReceipt{...receipt, challenge: 'd'.repeat(64)},
		diagnosticlog.DesktopHealthReceipt{...receipt, boot_id: '11111111-2222-4333-8444-555555555555'},
		diagnosticlog.DesktopHealthReceipt{...receipt, state: 'starting'},
		diagnosticlog.DesktopHealthReceipt{...receipt, state: 'stalled'},
		diagnosticlog.DesktopHealthReceipt{...receipt, state: 'unavailable'},
		diagnosticlog.DesktopHealthReceipt{...receipt, state: 'healthy'}] {
		verify_installed_health(invalid, ready, challenge) or { continue }
		return error('accepted an incompatible live health sample')
	}
	for invalid in [ready.installed.measurement.challenge, challenge.to_upper(), 'b'.repeat(63), 'z'.repeat(64)] {
		verify_installed_health(diagnosticlog.DesktopHealthReceipt{...receipt, challenge: invalid},
			ready, invalid) or { continue }
		return error('accepted an invalid or reused boot challenge')
	}
}
