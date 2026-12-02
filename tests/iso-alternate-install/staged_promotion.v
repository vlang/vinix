// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import json2
import os
import tools.accounts.trialboot
import tools.packages.pkgcore

struct HealthPromotionReceipt {
	format    int @[required]
	health    HealthPromotionBoot @[required]
	firmware  HealthPromotionImage @[required]
	variables string @[required]
}

struct HealthPromotionBoot {
	receipt trialboot.InstalledReadyReceipt @[required]
}

struct HealthPromotionImage {
	sha256 string @[required]
}

fn boot_staged_promotion(args []string) ! {
	if args.len != 5 {
		return error('usage: --boot-health-staged SYSTEM_UPDATE SIGNED_STATE HEALTHY_TRIAL_STATE PROMOTION_JSON NEW_STATE_DIR')
	}
	update, reference, trial, promotion, state := os.abs_path(args[0]), os.abs_path(args[1]), os.abs_path(args[2]), os.abs_path(args[3]), os.abs_path(args[4])
	hwhost.watch_interrupts()
	host := hwhost.find_host(hwhost.find_root(@FILE)!, 'x86_64', '')!
	result := json2.decode[HealthPromotionReceipt](os.read_file(promotion)!)!
	candidate := ready_receipt(trial, 'health-candidate')!
	if result.format != 1 || result.health.receipt != candidate
		|| candidate.installed.slot.esp_guid != next_guid
		|| pkgcore.hash_file(result.variables)! != result.firmware.sha256 {
		return error('promotion receipt differs from the verified candidate or staged bytes')
	}
	backing := os.join_path(reference, 'target.raw')
	pin := os.read_file(os.join_path(trial, 'input-sha256.txt'))!.all_before('\n').fields()
	if pin.len != 2 || pin[1] != 'target.raw' || !pkgcore.digest_valid(pin[0])
		|| pkgcore.hash_file(backing)! != pin[0] {
		return error('installed backing disk differs from the trial input')
	}
	os.mkdir(state, mode: 0o700)!
	disk := os.join_path(state, 'promoted.qcow2')
	checked_output(['qemu-img', 'create', '-f', 'qcow2', '-F', 'raw', '-b', backing, disk])!
	working := os.join_path(state, 'promoted-vars.fd')
	os.cp(result.variables, working)!
	if pkgcore.hash_file(working)! != result.firmware.sha256 {
		return error('writable firmware copy differs from the staged bytes')
	}
	reviewed := json2.decode[BootOnceReview](os.read_file(os.join_path(trial,
		'review-after-restore.json'))!)!
	t := BootOnceTrial{host: host, signing: Signing{update: update}, reference: reference,
		state: state, disk: disk, reviewed: reviewed}
	probe := t.health_probe('staged-promotion', candidate_tag, original_tag, next_guid, 'boot-alternate')!
	first := t.check_cold_promotion_boot(working, 'boot-staged-first', probe, candidate.boot_id)!
	second := t.check_cold_promotion_boot(working, 'boot-staged-second', probe, first)!
	if pkgcore.hash_file(backing)! != pin[0] || pkgcore.hash_file(result.variables)! != result.firmware.sha256 {
		return error('booting the promoted copy changed the staged image or backing')
	}
	println('HEALTHY PROMOTION BOOT PASS ${first} ${second} ${result.firmware.sha256}')
}
