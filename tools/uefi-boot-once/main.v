// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import json2
import os

const usage = 'Usage
  vinix-uefi-boot-once review OVMF_VARS CURRENT_ESP NEXT_ESP
  vinix-uefi-boot-once stage FINGERPRINT OVMF_VARS CURRENT_ESP NEXT_ESP NEW_VARS
  vinix-uefi-boot-once review-promote OVMF_VARS CURRENT_ESP NEXT_ESP
  vinix-uefi-boot-once stage-promote FINGERPRINT OVMF_VARS CURRENT_ESP NEXT_ESP NEW_VARS'

struct Selection {
	format        int = 1
	source_sha256 string
	current_esp   string
	next_esp      string
	boot_order    []u16
	next_option   u16
}

struct Review {
	selection   Selection
	fingerprint string
}

fn select_slots(image []u8, current string, next string) !(Selection, Variables) {
	current_esp := normalize_uuid(current)!
	next_esp := normalize_uuid(next)!
	if current_esp == next_esp {
		return error('current and next EFI partitions must differ')
	}
	vars := read_variables(image)!
	if vars.order.len == 0 {
		return error('firmware has no persistent BootOrder')
	}
	mut order := []u16{cap: vars.order.len / 2}
	for i := 0; i < vars.order.len; i += 2 {
		order << le16(vars.order, i)
	}
	default := vars.boots[order[0]] or { return error('first BootOrder entry is missing') }
	default_esp := esp_uuid(default) or { return error('first BootOrder entry is not an active Vinix GPT loader') }
	if default_esp != current_esp {
		return error('first BootOrder entry names a different EFI partition')
	}
	mut candidates := []u16{}
	for id, entry in vars.boots {
		esp := esp_uuid(entry) or { continue }
		if esp == next_esp {
			candidates << id
		}
	}
	if candidates.len != 1 {
		return error('expected exactly one enabled Vinix boot option for the candidate EFI partition')
	}
	selection := Selection{
		source_sha256: sha256.hexhash(image.bytestr())
		current_esp:   current_esp
		next_esp:      next_esp
		boot_order:    order
		next_option:   candidates[0]
	}
	return selection, vars
}

fn review(image []u8, current string, next string) !(Review, int) {
	selection, vars := select_slots(image, current, next)!
	if vars.append_at + boot_next(selection.next_option).len > variable_region_end {
		return error('firmware variable store has no space for BootNext')
	}
	fingerprint := sha256.hexhash(json2.encode(selection))
	return Review{selection, fingerprint}, vars.append_at
}

fn stage(fingerprint string, source string, current string, next string, output string) ! {
	mut image := read_image(source)!
	plan, position := review(image, current, next)!
	if plan.fingerprint != fingerprint {
		return error('firmware image or EFI partition selection differs from review')
	}
	for i, byte in boot_next(plan.selection.next_option) {
		image[position + i] = byte
	}
	publish(output, image)!
}

fn run(args []string) ! {
	if args.len == 4 && args[0] == 'review' {
		plan, _ := review(read_image(args[1])!, args[2], args[3])!
		println(json2.encode(plan))
	} else if args.len == 6 && args[0] == 'stage' {
		stage(args[1], args[2], args[3], args[4], args[5])!
	} else if args.len == 4 && args[0] == 'review-promote' {
		plan := plan_promotion(read_image(args[1])!, args[2], args[3])!
		println(json2.encode(plan.review))
	} else if args.len == 6 && args[0] == 'stage-promote' {
		stage_promotion(args[1], args[2], args[3], args[4], args[5])!
	} else {
		return error(usage)
	}
}

fn main() {
	run(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
