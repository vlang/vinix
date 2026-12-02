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

fn stage_healthy_promotion(request Request, fingerprint string, challenge string, candidate_esp string,
	previous_boot string, ready_path string, inventory string, host_name string, firmware PromotionRequest) !InstalledPromotion {
	if request.architecture != 'x86_64' {
		return error('health-gated OVMF promotion requires x86_64')
	}
	if !pkgcore.digest_valid(firmware.fingerprint) {
		return error('invalid firmware promotion fingerprint')
	}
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
