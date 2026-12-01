// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn check_recording(path string) ! {
	recording := hwhost.read_recording(os.read_bytes(path)!)!
	approved := recording.frames_at(7000)
	canceled := recording.frames_at(13000)
	if recording.rate != 48_000 || recording.channels != 2 {
		return error('${path}: expected 48000 Hz stereo WAV')
	}
	if approved < 11_500 || canceled > 12_000 {
		return error('${path}: ${approved} approved frames and ${canceled} canceled frames')
	}
	println('${path}: ${approved} approved frames and ${canceled} canceled frames')
}

fn main() {
	if os.args.len < 2 {
		eprintln('Usage: check-audio VIEWER.wav [VIEWER.wav ...]')
		exit(2)
	}
	for path in os.args[1..] {
		check_recording(path) or {
			eprintln(err)
			exit(1)
		}
	}
}
