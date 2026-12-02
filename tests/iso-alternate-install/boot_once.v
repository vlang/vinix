// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import json2
import os
import tools.accounts.trialboot
import tools.packages.pkgcore
import tools.sourcecommand

struct BootOnceSelection {
	source_sha256 string @[required]
	boot_order    []u16  @[required]
	next_option   u16    @[required]
}

struct BootOnceReview {
	selection   BootOnceSelection @[required]
	fingerprint string            @[required]
}

fn retained_receipt(state string, name string) !trialboot.InstalledReceipt {
	return json2.decode[trialboot.InstalledReceipt](os.read_file(os.join_path(state,
		name + '.receipt.json'))!)!
}

fn verify_receipt(state string, name string, reference string, previous string, challenge string) ! {
	fresh := retained_receipt(state, name)!
	known := retained_receipt(reference, previous)!
	measurement := trialboot.Receipt{
		...fresh.measurement
		challenge: known.measurement.challenge
	}
	if fresh.measurement.challenge != challenge || fresh.slot != known.slot
		|| measurement != known.measurement {
		return error('installed slot identity or challenge differs in ${name}')
	}
}

fn boot_retained(host hwhost.Host, state string, disk string, vars string, spec Boot) ! {
	log := os.join_path(state, spec.name + '.log')
	argv := ['-machine', 'q35,smm=off', ...host.accelerator(), '-m', '1536', '-drive',
		'if=pflash,format=raw,unit=0,readonly=on,file=${host.firmware.replace(',', ',,')}', '-drive',
		'if=pflash,format=raw,unit=1,file=${vars.replace(',', ',,')}', '-drive',
		'format=qcow2,file=${disk.replace(',', ',,')},cache=none', '-display', 'none', '-monitor',
		'none', '-nic', 'none', '-no-reboot']
	receive_receipt(host, state, log, argv, spec)!
}

fn review_once(tool string, state string, name string, vars string) !BootOnceReview {
	value := checked_output([tool, 'review', vars, old_guid, next_guid])!
	os.write_file(os.join_path(state, name + '.json'), value)!
	return json2.decode[BootOnceReview](value)
}

fn refuse(args []string, expected string) ! {
	result := sourcecommand.capture(args, os.environ(), 30, pkgcore.max_metadata, unsafe { nil })!
	if result.status == 0 || !result.stderr.contains(expected) {
		return error('expected refusal containing ${expected}: ${result.stdout}${result.stderr}')
	}
}

fn boot_once(args []string) ! {
	if args.len != 5 {
		return error('usage: run --boot-once BOOT_ONCE SYSTEM_UPDATE SIGNED_QEMU_EVIDENCE_DIR OVMF_VARS NEW_STATE_DIR')
	}
	tool, update, reference, template, state := os.abs_path(args[0]), os.abs_path(args[1]), os.abs_path(args[2]), os.abs_path(args[3]), os.abs_path(args[4])
	os.mkdir(state, mode: 0o700)!
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, 'x86_64', '')!
	signing := Signing{ update: update }
	backing := os.join_path(reference, 'target.qcow2')
	backing_digest := pkgcore.hash_file(backing)!
	disk := os.join_path(state, 'boot-once.qcow2')
	checked_output(['qemu-img', 'create', '-f', 'qcow2', '-F', 'qcow2', '-b', backing, disk])!
	source := os.join_path(state, 'original-vars.fd')
	select_esp_pair(template, source)!
	initial := signing.challenge(state, 'boot-default')!
	boot_retained(host, state, disk, source, Boot{
		name:      'boot-default'
		expect:    'VINIX SLOT EXISTING ${original_tag}'
		challenge: initial
	})!
	verify_receipt(state, 'boot-default', reference, 'rollback-original', initial)!
	reviewed := review_once(tool, state, 'review-original', source)!
	if reviewed.selection.boot_order.len == 0 || reviewed.selection.boot_order[0] != 1
		|| reviewed.selection.next_option != 2
		|| reviewed.selection.source_sha256 != pkgcore.hash_file(source)! {
		return error('expected original Boot0001 and candidate Boot0002')
	}
	staged := os.join_path(state, 'one-shot-vars.fd')
	stage := [tool, 'stage', reviewed.fingerprint, source, old_guid, next_guid]
	refuse([tool, 'stage', '0'.repeat(64), source, old_guid, next_guid, staged],
		'differs from review')!
	refuse([...stage, source], 'firmware output path already exists')!
	checked_output([...stage, staged])!
	refuse([tool, 'review', staged, old_guid, next_guid], 'pending BootNext')!
	preboot := os.join_path(state, 'staged-before-boot.fd')
	os.cp(staged, preboot)!
	trial := signing.challenge(state, 'boot-candidate-once')!
	boot_retained(host, state, disk, staged, Boot{
		name:      'boot-candidate-once'
		expect:    'VINIX SLOT EXISTING ${candidate_tag}'
		challenge: trial
	})!
	verify_receipt(state, 'boot-candidate-once', reference, 'boot-alternate', trial)!
	consumed := review_once(tool, state, 'review-after-candidate', staged)!
	if consumed.selection.boot_order != reviewed.selection.boot_order {
		return error('firmware BootOrder changed during the one-shot boot')
	}
	restored := signing.challenge(state, 'boot-restored-default')!
	boot_retained(host, state, disk, staged, Boot{
		name:      'boot-restored-default'
		expect:    'VINIX SLOT EXISTING ${original_tag}'
		challenge: restored
	})!
	verify_receipt(state, 'boot-restored-default', reference, 'rollback-original', restored)!
	final_review := review_once(tool, state, 'review-after-restore', staged)!
	if final_review.selection.boot_order != reviewed.selection.boot_order
		|| pkgcore.hash_file(source)! != reviewed.selection.source_sha256
		|| pkgcore.hash_file(backing)! != backing_digest {
		return error('firmware default, source image or backing disk changed')
	}
	os.write_file(os.join_path(state, 'input-sha256.txt'), [
		backing_digest + '  target.qcow2',
		reviewed.selection.source_sha256 + '  original-vars.fd',
	].join('\n') + '\n')!
	println('Verified signed installed slot receipts for the default, one-shot candidate and restored default. BootNext was consumed and BootOrder was preserved.')
}
