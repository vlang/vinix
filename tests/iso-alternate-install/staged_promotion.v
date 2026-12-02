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

struct SelectedTemplateProof {
	sha256      string @[required]
	default_esp string @[required]
	name        string @[required]
}

struct TemplateChangeProof {
	selected        SelectedTemplateProof @[required]
	previous_sha256 string @[required]
}

fn select_test_template(tool string, bank string, expected string, source string, sha string, esp string,
	report string) !SelectedTemplateProof {
	selected := checked_output([tool, 'select-template', bank, expected, source, sha, esp])!
	os.write_file(report, selected)!
	change := json2.decode[TemplateChangeProof](selected)!
	previous := if expected == 'none' { '' } else { expected }
	if change.previous_sha256 != previous || change.selected.sha256 != sha || change.selected.default_esp != esp {
		return error('firmware selection receipt differs from the approved transition')
	}
	query := checked_output([tool, 'selected-template', bank])!
	if json2.decode[SelectedTemplateProof](query)! != change.selected {
		return error('selected firmware template differs from the transition receipt')
	}
	return change.selected
}

fn prepare_test_promotion(tool string, state string, trial string, result HealthPromotionReceipt,
	working string) !SelectedTemplateProof {
	bank := os.join_path(state, 'template-bank')
	os.mkdir(bank, mode: 0o700)!
	original := os.join_path(trial, 'original-vars.fd')
	sha := pkgcore.hash_file(original)!
	pins := os.read_lines(os.join_path(trial, 'input-sha256.txt'))!
	if pins.len != 2 || pins[1].fields() != [sha, 'original-vars.fd'] {
		return error('original firmware differs from the trial input')
	}
	saved := select_test_template(tool, bank, 'none', original, sha, old_guid,
		os.join_path(state, 'select-original.json'))!
	select_test_template(tool, bank, sha, result.variables, result.firmware.sha256, next_guid,
		os.join_path(state, 'select-promoted.json'))!
	checked_output([tool, 'prepare-template', bank, result.firmware.sha256, working])!
	return saved
}

fn boot_staged_promotion(args []string) ! {
	if args.len !in [5, 6] {
		return error('usage: --boot-health-staged SYSTEM_UPDATE SIGNED_STATE HEALTHY_TRIAL_STATE PROMOTION_JSON NEW_STATE_DIR [OVMF_TOOL]')
	}
	update, reference, trial, promotion, state := os.abs_path(args[0]), os.abs_path(args[1]), os.abs_path(args[2]), os.abs_path(args[3]), os.abs_path(args[4])
	tool := if args.len == 6 { os.abs_path(args[5]) } else { '' }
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
	mut saved := ?SelectedTemplateProof(none)
	if tool == '' {
		os.cp(result.variables, working)!
	} else {
		saved = prepare_test_promotion(tool, state, trial, result, working)!
	}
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
	if original := saved {
		bank := os.join_path(state, 'template-bank')
		retained := os.join_path(bank, original.name)
		select_test_template(tool, bank, result.firmware.sha256, retained, original.sha256,
			original.default_esp, os.join_path(state, 'select-restored.json'))!
		restored := os.join_path(state, 'restored-vars.fd')
		checked_output([tool, 'prepare-template', bank, original.sha256, restored])!
		if pkgcore.hash_file(restored)! != original.sha256 {
			return error('restored firmware differs from the original template')
		}
		fallback := t.health_probe('restored-template', original_tag, 'iso-preview-2026-11-28',
			old_guid, 'rollback-original')!
		fresh := t.check_cold_promotion_boot(restored, 'boot-selected-restore', fallback, second)!
		if pkgcore.hash_file(retained)! != original.sha256
			|| pkgcore.hash_file(os.join_path(bank, 'vars-${result.firmware.sha256}.fd'))! != result.firmware.sha256 {
			return error('booting writable copies changed a retained firmware template')
		}
		println('FIRMWARE TEMPLATE RESTORE PASS ${fresh} ${original.sha256}')
	}
	if pkgcore.hash_file(backing)! != pin[0] || pkgcore.hash_file(result.variables)! != result.firmware.sha256 {
		return error('booting the promoted copy changed the staged image or backing')
	}
	println('HEALTHY PROMOTION BOOT PASS ${first} ${second} ${result.firmware.sha256}')
}
