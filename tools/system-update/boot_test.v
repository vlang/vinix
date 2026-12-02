// SPDX-License-Identifier: GPL-2.0-or-later
module main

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
