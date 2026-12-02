// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import json2
import os
import tools.packages.pkgcore

struct PromotionSelection {
	format              int    @[required]
	operation           string @[required]
	source_sha256       string @[required]
	current_esp         string @[required]
	next_esp            string @[required]
	boot_order          []u16  @[required]
	proposed_boot_order []u16  @[required]
	next_option         u16    @[required]
}

struct PromotionReview {
	selection   PromotionSelection @[required]
	fingerprint string             @[required]
}

struct PromotionEvidence {
	outcome              string = 'promoted-verified'
	staged_sha256        string
	first_promoted_boot  string
	second_promoted_boot string
	reversed_boot        string
	restored_boot        string
}

fn (t BootOnceTrial) staged_promotion() !string {
	checked_input := review_once(t.tool, t.state, 'review-consumed-trial', t.staged)!
	if checked_input.selection.boot_order != t.reviewed.selection.boot_order {
		return error('one-shot trial changed the persistent boot order')
	}
	review := checked_output([t.tool, 'review-promote', t.staged, old_guid, next_guid])!
	os.write_file(os.join_path(t.state, 'review-promotion.json'), review)!
	plan := json2.decode[PromotionReview](review)!
	next := checked_input.selection.next_option
	mut order := [next]
	order << checked_input.selection.boot_order.filter(it != next)
	if plan.selection.format != 1 || plan.selection.operation != 'promote' || plan.selection.current_esp != old_guid
		|| plan.selection.next_esp != next_guid || plan.selection.next_option != next
		|| plan.selection.source_sha256 != checked_input.selection.source_sha256
		|| plan.selection.boot_order != checked_input.selection.boot_order
		|| plan.selection.proposed_boot_order != order {
		return error('promotion review differs from the verified original and candidate')
	}
	prepared := os.join_path(t.state, 'promoted-before-boot.fd')
	refuse([t.tool, 'stage-promote', checked_input.fingerprint, t.staged, old_guid, next_guid, prepared],
		'differs from review')!
	if os.exists(prepared) { return error('one-shot fingerprint created a promotion image') }
	refuse([t.tool, 'review-promote', os.join_path(t.state, 'staged-before-boot.fd'), old_guid, next_guid],
		'pending BootNext')!
	checked_output([t.tool, 'stage-promote', plan.fingerprint, t.staged, old_guid, next_guid, prepared])!
	if pkgcore.hash_file(t.staged)! != plan.selection.source_sha256 {
		return error('promotion modified the consumed trial variables')
	}
	return prepared
}

fn (t BootOnceTrial) check_cold_promotion_boot(vars string, name string, probe HealthProbe, prior_boot string) !string {
	challenge := t.signing.challenge(t.state, name)!
	boot_retained(t.host, t.state, t.disk, vars, Boot{
		name:      name
		expect:    'VINIX SLOT EXISTING ${probe.release}'
		challenge: challenge
	})!
	verify_receipt(t.state, name, t.reference, probe.reference, challenge)!
	ready := ready_receipt(t.state, name)!
	t.check_health_receipt(probe, name, challenge, os.join_path(t.state, name + '.ready.json'),
		prior_boot, hwhost.now_ms() + 30_000)!
	return ready.boot_id
}

fn (t BootOnceTrial) qualify_promotion(candidate HealthProbe, original HealthProbe) ! {
	prepared := t.staged_promotion()!
	pin := pkgcore.hash_file(prepared)!
	promoted := os.join_path(t.state, 'promoted-vars.fd')
	os.cp(prepared, promoted)!
	trial := ready_receipt(t.state, candidate.name)!
	first := t.check_cold_promotion_boot(promoted, 'boot-promoted-default', candidate, trial.boot_id)!
	second := t.check_cold_promotion_boot(promoted, 'boot-promoted-repeat', candidate, first)!
	reverse := checked_output([t.tool, 'review-promote', promoted, next_guid, old_guid])!
	os.write_file(os.join_path(t.state, 'review-promoted-reversal.json'), reverse)!
	reversal := json2.decode[PromotionReview](reverse)!
	if reversal.selection.proposed_boot_order != t.reviewed.selection.boot_order {
		return error('restoring the old default would change other boot entries')
	}
	reversed := os.join_path(t.state, 'reversed-vars.fd')
	checked_output([t.tool, 'stage-promote', reversal.fingerprint, promoted, next_guid, old_guid, reversed])!
	old_default := t.check_cold_promotion_boot(reversed, 'boot-reversed-default', original, second)!
	restored := os.join_path(t.state, 'restored-vars.fd')
	os.cp(t.source, restored)!
	old := t.check_cold_promotion_boot(restored, 'boot-retained-original', original, old_default)!
	if pkgcore.hash_file(prepared)! != pin {
		return error('booting the promoted copy changed the prepared firmware image')
	}
	report := PromotionEvidence{
		staged_sha256:        pin
		first_promoted_boot:  first
		second_promoted_boot: second
		reversed_boot:        old_default
		restored_boot:        old
	}
	os.write_file(os.join_path(t.state, 'promotion-result.json'), json2.encode(report) + '\n')!
}
