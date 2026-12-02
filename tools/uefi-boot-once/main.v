// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os
import tools.ovmfboot

const usage = 'Usage
  vinix-uefi-boot-once review OVMF_VARS CURRENT_ESP NEXT_ESP
  vinix-uefi-boot-once stage FINGERPRINT OVMF_VARS CURRENT_ESP NEXT_ESP NEW_VARS
  vinix-uefi-boot-once review-promote OVMF_VARS CURRENT_ESP NEXT_ESP
  vinix-uefi-boot-once stage-promote FINGERPRINT OVMF_VARS CURRENT_ESP NEXT_ESP NEW_VARS
  vinix-uefi-boot-once selected-template BANK
  vinix-uefi-boot-once select-template BANK EXPECTED_CURRENT_SHA256 INPUT_VARS INPUT_SHA256 DEFAULT_ESP
  vinix-uefi-boot-once prepare-template BANK EXPECTED_SELECTED_SHA256 NEW_VARS'

fn run(args []string) ! {
	if args.len == 4 && args[0] == 'review' {
		println(json2.encode(ovmfboot.review_once(args[1], args[2], args[3])!))
	} else if args.len == 6 && args[0] == 'stage' {
		ovmfboot.stage(args[1], args[2], args[3], args[4], args[5])!
	} else if args.len == 4 && args[0] == 'review-promote' {
		println(json2.encode(ovmfboot.review_promotion(args[1], args[2], args[3])!))
	} else if args.len == 6 && args[0] == 'stage-promote' {
		ovmfboot.stage_promotion(args[1], args[2], args[3], args[4], args[5])!
	} else if args.len == 2 && args[0] == 'selected-template' {
		println(json2.encode(ovmfboot.selected_template(args[1])!))
	} else if args.len == 6 && args[0] == 'select-template' {
		println(json2.encode(ovmfboot.select_template(args[1], args[2], args[3], args[4], args[5])!))
	} else if args.len == 4 && args[0] == 'prepare-template' {
		ovmfboot.prepare_template(args[1], args[2], args[3])!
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
