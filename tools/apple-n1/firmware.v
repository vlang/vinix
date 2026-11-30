// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Makes the firmware file of the N1 (Wi-Fi and Bluetooth of the M5) from the macOS of
// this Mac, for this Mac:
//
//	tools/apple-n1/firmware [--model j716c] [--source DIRECTORY] OUTPUT
//
// It is Apple's and stays on the Mac: neither the repository nor a release has it. The
// kernel reads it from /lib/firmware/apple/centauri/<model>-ftab.bin.
module main

import ftab
import os

fn fail(message string) {
	eprintln('firmware: ${message}')
	exit(1)
}

fn this_model() string {
	result := os.exec(['/usr/sbin/sysctl', '-n', 'hw.target'])
	name := result.output.trim_space().to_lower()
	if result.exit_code != 0 || !name.ends_with('ap') {
		return ''
	}
	return name[..name.len - 2]
}

// The firmware directory of the macOS this Mac boots.
fn this_source() string {
	for volume in os.ls('/System/Volumes/Preboot') or { [] } {
		boot := '/System/Volumes/Preboot/${volume}/boot'
		active := os.read_file('${boot}/active') or { continue }
		directory := '${boot}/${active.trim_space()}/usr/standalone/firmware/Centauri'
		if os.is_file('${directory}/${ftab.image_name}') {
			return directory
		}
	}
	return ''
}

fn main() {
	mut model := ''
	mut source := ''
	mut output := ''
	mut args := os.args[1..].clone()
	for args.len > 0 {
		arg := args[0]
		args.delete(0)
		if arg in ['--model', '--source'] {
			if args.len == 0 {
				fail('${arg} needs a value')
			}
			if arg == '--model' {
				model = args[0]
			} else {
				source = args[0]
			}
			args.delete(0)
		} else if arg.starts_with('-') || output != '' {
			fail('usage: firmware [--model MODEL] [--source DIRECTORY] OUTPUT')
		} else {
			output = arg
		}
	}
	if output == '' {
		fail('usage: firmware [--model MODEL] [--source DIRECTORY] OUTPUT')
	}
	if model == '' {
		model = this_model()
	}
	if !ftab.valid_model(model) {
		fail('no Mac model: "${model}"')
	}
	if source == '' {
		source = this_source()
	}
	if source == '' {
		fail('the macOS of this Mac has no firmware for an N1')
	}
	image := os.read_bytes('${source}/${ftab.image_name}') or {
		fail('${source}: ${err}')
		return
	}
	ticket := os.read_bytes('${source}/${ftab.ticket_name(model)}') or {
		fail('no ticket for ${model}: ${err}')
		return
	}
	data := ftab.personalize(image, ticket) or {
		fail(err.msg())
		return
	}
	os.mkdir_all(os.dir(os.abs_path(output))) or { fail(err.msg()) }
	os.write_file_array(output, data) or { fail(err.msg()) }
	println('${output}: ${data.len} bytes for ${model}, to be ${ftab.firmware_name(model)}')
}
