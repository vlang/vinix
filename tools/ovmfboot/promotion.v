// SPDX-License-Identifier: GPL-2.0-or-later
module ovmfboot

import crypto.sha256
import json2

pub struct PromotionSelection {
pub:
	format              int    = 1
	operation           string = 'promote'
	source_sha256       string
	current_esp         string
	next_esp            string
	boot_order          []u16
	proposed_boot_order []u16
	next_option         u16
}

pub struct PromotionReview {
pub:
	selection   PromotionSelection
	fingerprint string
}

pub struct StagedPromotion {
pub:
	review PromotionReview
	sha256 string
}

struct Promotion {
	review      PromotionReview
	order_at    int
	append_at   int
	replacement []u8
}

fn plan_promotion(image []u8, current string, next string) !Promotion {
	selection, vars := select_slots(image, current, next)!
	mut proposed := [selection.next_option]
	mut seen := map[u16]bool{}
	for option in selection.boot_order {
		if option in seen {
			return error('duplicate boot option in BootOrder')
		}
		seen[option] = true
		if option != selection.next_option {
			proposed << option
		}
	}
	if selection.next_option !in seen {
		return error('candidate boot option is missing from BootOrder')
	}
	replacement := boot_variable('BootOrder', proposed)
	if vars.append_at + replacement.len > variable_region_end {
		return error('firmware variable store has no space for a replacement BootOrder')
	}
	promotion := PromotionSelection{
		source_sha256:       selection.source_sha256
		current_esp:         selection.current_esp
		next_esp:            selection.next_esp
		boot_order:          selection.boot_order
		proposed_boot_order: proposed
		next_option:         selection.next_option
	}
	return Promotion{
		review:      PromotionReview{promotion, sha256.hexhash(json2.encode(promotion))}
		order_at:    vars.order_at
		append_at:   vars.append_at
		replacement: replacement
	}
}

pub fn review_promotion(source string, current string, next string) !PromotionReview {
	return plan_promotion(read_image(source)!, current, next)!.review
}

fn approved_promotion(image []u8, fingerprint string, current string, next string) !Promotion {
	plan := plan_promotion(image, current, next)!
	if plan.review.fingerprint != fingerprint {
		return error('firmware image or boot promotion differs from review')
	}
	return plan
}

fn apply_promotion(mut image []u8, plan Promotion) StagedPromotion {
	// Publish the final state of an EDK II replacement. The old active record
	// becomes deleted and the new record occupies the verified erased tail.
	image[plan.order_at + 2] = 0x3c
	for i, byte in plan.replacement {
		image[plan.append_at + i] = byte
	}
	return StagedPromotion{plan.review, sha256.hexhash(image.bytestr())}
}

pub fn stage_promotion(fingerprint string, source string, current string, next string, output string) !StagedPromotion {
	mut image := read_image(source)!
	plan := approved_promotion(image, fingerprint, current, next)!
	staged := apply_promotion(mut image, plan)
	publish(output, image)!
	return staged
}
