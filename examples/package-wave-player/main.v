// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import tools.packages.audiopcm

fn play(path string) ! {
	mut document := os.open_file(path, 'rbn')!
	defer { document.close() }
	wave := read_wave(mut document)!
	mut output := audiopcm.connect()!
	defer { output.close() }
	mut buffer := []u8{len: audiopcm.chunk_limit}
	defer { unsafe { buffer.free() } }
	mut remaining := wave.bytes
	for remaining > 0 {
		length := if remaining < buffer.len { int(remaining) } else { buffer.len }
		mut frames := buffer[..length]
		read_bytes(document, mut frames)!
		// The SDK borrows this view until it receives the write acknowledgement.
		output.write(frames)!
		remaining -= u32(length)
	}
	output.drain()!
}

fn main() {
	if os.args.len != 2 {
		eprintln('Usage: wave-player FILE.wav')
		exit(2)
	}
	play(os.args[1]) or {
		eprintln('Wave Player could not play the document. ${err}')
		exit(1)
	}
}
