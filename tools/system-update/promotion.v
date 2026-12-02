// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import tools.ovmfboot
import tools.packages.pkgcore

struct PromotionRequest {
	fingerprint string
	source      string
	current_esp string
	output      string
}

struct InstalledPromotion {
	format    int = 1
	health    InstalledHealthObservation
	firmware  ovmfboot.StagedPromotion
	variables string
}

struct PromotionSelectionRequest {
	fingerprint string
	bank        string
	expected    string
	current_esp string
}

struct InstalledPromotionSelection {
	format   int = 1
	health   InstalledHealthObservation
	firmware ovmfboot.StagedPromotion
	template ovmfboot.TemplateSelection
}

fn validate_promotion(architecture string, fingerprint string) ! {
	if architecture != 'x86_64' {
		return error('health-gated OVMF promotion requires x86_64')
	}
	if !pkgcore.digest_valid(fingerprint) {
		return error('invalid firmware promotion fingerprint')
	}
}

fn stage_healthy_promotion(request Request, fingerprint string, challenge string, candidate_esp string,
	previous_boot string, ready_path string, inventory string, host_name string, firmware PromotionRequest) !InstalledPromotion {
	validate_promotion(request.architecture, firmware.fingerprint)!
	reviewed := ovmfboot.review_promotion(firmware.source, firmware.current_esp, candidate_esp)!
	if reviewed.fingerprint != firmware.fingerprint {
		return error('firmware image or boot promotion differs from review')
	}
	observed := observe_installed_health(request, fingerprint, challenge, candidate_esp,
		previous_boot, ready_path, inventory, host_name)!
	if update_stage_stopped() { return error('installed promotion interrupted') }
	output := os.abs_path(firmware.output)
	staged := ovmfboot.stage_promotion(firmware.fingerprint, firmware.source, firmware.current_esp,
		observed.receipt.installed.slot.esp_guid, output)!
	return InstalledPromotion{health: observed, firmware: staged, variables: output}
}

fn select_healthy_promotion(request Request, fingerprint string, challenge string, candidate_esp string,
	previous_boot string, ready_path string, inventory string, host_name string, firmware PromotionSelectionRequest) !InstalledPromotionSelection {
	validate_promotion(request.architecture, firmware.fingerprint)!
	pending := ovmfboot.begin_template_promotion(firmware.bank, firmware.expected,
		firmware.fingerprint, firmware.current_esp, candidate_esp)!
	observed := observe_installed_health(request, fingerprint, challenge, candidate_esp,
		previous_boot, ready_path, inventory, host_name)!
	if update_stage_stopped() { return error('installed promotion interrupted') }
	if observed.receipt.installed.slot.esp_guid != pending.review.selection.next_esp {
		return error('verified installed slot differs from the firmware promotion')
	}
	staged, selected := pending.commit()!
	return InstalledPromotionSelection{health: observed, firmware: staged, template: selected}
}
