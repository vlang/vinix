// SPDX-License-Identifier: GPL-2.0-or-later
module main

import encoding.binary
import os

fn chunk(name string, payload []u8) []u8 {
	mut bytes := name.bytes()
	mut size := []u8{len: 4}
	binary.little_endian_put_u32(mut size, u32(payload.len))
	bytes << size
	bytes << payload
	if payload.len % 2 == 1 { bytes << 0 }
	return bytes
}

fn fixture_document(chunks [][]u8) []u8 {
	mut bytes := 'RIFF\x00\x00\x00\x00WAVE'.bytes()
	for item in chunks { bytes << item }
	binary.little_endian_put_u32(mut bytes[4..8], u32(bytes.len - 8))
	return bytes
}

fn expect_rejection(path string, bytes []u8) ! {
	os.write_file_array(path, bytes)!
	mut document := os.open_file(path, 'rbn')!
	defer { document.close() }
	if _ := read_wave(mut document) { return error('accepted malformed or unsupported WAV') }
}

fn test_wave_parser_reads_exact_frames_and_refuses_malformed_chunks() {
	path := os.join_path(os.temp_dir(), 'vinix-wave-parser-${os.getpid()}.wav')
	defer { os.rm(path) or {} }
	format := [u8(1), 0, 2, 0, 0x80, 0xbb, 0, 0, 0x00, 0xee, 0x02, 0, 4, 0, 16, 0]
	frames := [u8(0xff), 0x7f, 0x01, 0x80, 0x21, 0x43, 0x65, 0x87]
	fmt := chunk('fmt ', format)
	data := chunk('data', frames)
	metadata := chunk('JUNK', [u8(0xa1), 0xb2, 0xc3])
	mut extended_format := format.clone()
	extended_format << [u8(0), 0]
	for format_chunk in [fmt, chunk('fmt ', extended_format)] {
		valid := fixture_document([metadata, format_chunk, data, metadata])
		os.write_file_array(path, valid)!
		mut document := os.open_file(path, 'rbn')!
		defer { document.close() }
		wave := read_wave(mut document)!
		if wave.offset != i64(12 + metadata.len + format_chunk.len + 8) || wave.bytes != u32(frames.len) {
			panic('WAV chunk data range changed')
		}
		mut read := []u8{len: 8}
		read_bytes(document, mut read)!
		if read != frames { panic('WAV sample bytes changed') }
	}
	for invalid in [fixture_document([fmt]), fixture_document([data, fmt]), fixture_document([fmt, fmt, data]),
		fixture_document([fmt, data, data]), fixture_document([fmt, chunk('data', [])]),
		fixture_document([fmt, chunk('data', frames[..5])]), fixture_document([fmt, data, metadata[..metadata.len - 1]]),
		fixture_document([fmt, data, 'junk'.bytes()])] {
		expect_rejection(path, invalid)!
	}
	for index in [0, 2, 4, 8, 12, 14] {
		mut changed := format.clone()
		changed[index] ^= 1
		expect_rejection(path, fixture_document([chunk('fmt ', changed), data]))!
	}
	mut extension := format.clone()
	extension << [u8(1), 0]
	expect_rejection(path, fixture_document([chunk('fmt ', extension), data]))!
	mut valid := fixture_document([fmt, data])
	expect_rejection(path, valid[..valid.len - 1])!
	valid[0] = `X`
	expect_rejection(path, valid)!
}
