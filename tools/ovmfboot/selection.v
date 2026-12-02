// SPDX-License-Identifier: GPL-2.0-or-later
module ovmfboot

import crypto.sha256
import json2

pub struct Selection {
pub:
	format        int = 1
	source_sha256 string
	current_esp   string
	next_esp      string
	boot_order    []u16
	next_option   u16
}

pub struct Review {
pub:
	selection   Selection
	fingerprint string
}

fn default_esp(vars Variables) !string {
	if vars.order.len == 0 {
		return error('firmware has no persistent BootOrder')
	}
	entry := vars.boots[le16(vars.order, 0)] or { return error('first BootOrder entry is missing') }
	return esp_uuid(entry) or { return error('first BootOrder entry is not an active Vinix GPT loader') }
}

fn select_slots(image []u8, current string, next string) !(Selection, Variables) {
	current_esp := normalize_uuid(current)!
	next_esp := normalize_uuid(next)!
	if current_esp == next_esp {
		return error('current and next EFI partitions must differ')
	}
	vars := read_variables(image)!
	if default_esp(vars)! != current_esp {
		return error('first BootOrder entry names a different EFI partition')
	}
	mut order := []u16{cap: vars.order.len / 2}
	for i := 0; i < vars.order.len; i += 2 {
		order << le16(vars.order, i)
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

pub fn stage(fingerprint string, source string, current string, next string, output string) ! {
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

pub fn review_once(path string, current string, next string) !Review {
	plan, _ := review(read_image(path)!, current, next)!
	return plan
}
