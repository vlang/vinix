// SPDX-License-Identifier: GPL-2.0-or-later
module main

import encoding.binary
import os
import tools.packages.audiopcm

#include <sys/stat.h>

fn C.fstat(int, &C.stat) int

struct WaveData {
	offset i64
	bytes  u32
}

fn read_bytes(document &os.File, mut destination []u8) ! {
	if document.read(mut destination)! != destination.len {
		return error('WAV document ended unexpectedly')
	}
}

fn read_wave(mut document os.File) !WaveData {
	mut info := C.stat{}
	if C.fstat(document.fd, &info) != 0 || info.st_mode & 0o170000 != 0o100000 {
		return error('WAV input must be a regular file')
	}
	mut riff := []u8{len: 12}
	defer { unsafe { riff.free() } }
	read_bytes(document, mut riff)!
	end := i64(binary.little_endian_u32_at(riff, 4)) + 8
	if unsafe { tos(&riff[0], 4) } != 'RIFF' || unsafe { tos(&riff[8], 4) } != 'WAVE'
		|| end < riff.len || end != info.st_size {
		return error('Invalid RIFF/WAVE header or file size')
	}
	mut offset := i64(riff.len)
	mut have_format := false
	mut data := WaveData{}
	mut header := []u8{len: 8}
	defer { unsafe { header.free() } }
	for offset < end {
		if end - offset < header.len { return error('Truncated WAV chunk header') }
		read_bytes(document, mut header)!
		length := binary.little_endian_u32_at(header, 4)
		payload := offset + header.len
		next := payload + i64(length) + i64(length & 1)
		if next > end { return error('Truncated WAV chunk or missing padding') }
		name := unsafe { tos(&header[0], 4) }
		match name {
			'fmt ' {
				if have_format { return error('WAV document has duplicate format chunks') }
				read_format(document, length)!
				have_format = true
			}
			'data' {
				if !have_format || data.offset != 0 || length == 0 || length % 4 != 0 {
					return error('Invalid or duplicate WAV sample data')
				}
				data = WaveData{offset: payload, bytes: length}
			}
			else {}
		}
		document.seek(next, .start)!
		offset = next
	}
	if data.offset == 0 { return error('WAV document has no sample data') }
	document.seek(data.offset, .start)!
	return data
}

fn read_format(document &os.File, length u32) ! {
	if length != 16 && length != 18 { return error('Unsupported WAV format chunk size') }
	mut format := []u8{len: 18}
	defer { unsafe { format.free() } }
	mut encoding := format[..int(length)]
	read_bytes(document, mut encoding)!
	if binary.little_endian_u16_at(format, 0) != 1
		|| binary.little_endian_u16_at(format, 2) != audiopcm.channels
		|| binary.little_endian_u32_at(format, 4) != audiopcm.sample_rate
		|| binary.little_endian_u32_at(format, 8) != audiopcm.sample_rate * 4
		|| binary.little_endian_u16_at(format, 12) != 4
		|| binary.little_endian_u16_at(format, 14) != 16
		|| binary.little_endian_u16_at(format, 16) != 0 {
		return error('WAV playback requires 48 kHz, 16-bit stereo PCM')
	}
}
