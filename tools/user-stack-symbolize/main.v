// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import json2
import os

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

const stack_limit = 16
const maps_limit = 2 * 1024 * 1024
const elf_limit = 128 * 1024 * 1024

struct Stack {
	version int      @[required]
	pid     int      @[required]
	tid     int      @[required]
	status  string   @[required]
	frames  []string @[required]
}

struct Frame {
	address string
mut:
	status          string = 'unmapped'
	image_sha256    ?string
	object_address  ?string
	function        ?string
	function_offset ?string
	source          ?SourceLocation
}

struct Report {
	version      int = 1
	pid          int
	tid          int
	status       string
	stack_sha256 string
	maps_sha256  string
	frames       []Frame
}

fn hex_digit(byte u8) bool {
	return (byte >= `0` && byte <= `9`) || (byte >= `a` && byte <= `f`)
}

fn hex_value(text string) !u64 {
	if text.len < 1 || text.len > 16 { return error('invalid hexadecimal field') }
	mut value := u64(0)
	for byte in text {
		if !hex_digit(byte) { return error('invalid hexadecimal field') }
		digit := if byte <= `9` { byte - `0` } else { byte - `a` + 10 }
		value = (value << 4) | u64(digit)
	}
	return value
}

fn frame_address(text string) !u64 {
	if !text.starts_with('0x') { return error('invalid frame address') }
	address := hex_value(text[2..])!
	if address == 0 { return error('invalid frame address') }
	return address
}

fn read_exact(fd int, mut bytes []u8) ! {
	mut offset := 0
	for offset < bytes.len {
		count := unsafe { C.read(fd, &bytes[offset], uint(bytes.len - offset)) }
		if count < 0 && C.errno == C.EINTR { continue }
		if count <= 0 { return error('could not read complete evidence file') }
		offset += int(count)
	}
}

fn pinned_bytes(path string, digest string, limit int, label string) ![]u8 {
	if digest.len != 64 || !digest.bytes().all(hex_digit(it)) {
		return error('${label} SHA-256 must be 64 lowercase hexadecimal digits')
	}
	fd := C.open(path.str, C.O_RDONLY | C.O_CLOEXEC | C.O_NOFOLLOW | C.O_NONBLOCK)
	if fd < 0 { return error('could not open ${label} evidence') }
	defer { C.close(fd) }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_mode & C.S_IFMT != C.S_IFREG
		|| info.st_size <= 0 || info.st_size > limit {
		return error('${label} evidence must be a nonempty bounded regular file')
	}
	mut data := []u8{len: int(info.st_size)}
	read_exact(fd, mut data)!
	mut extra := u8(0)
	if C.read(fd, &extra, 1) != 0 || sha256.sum(data).hex() != digest {
		return error('${label} evidence does not match its SHA-256')
	}
	return data
}

fn validate_stack(stack Stack) ! {
	if stack.version != 1 || stack.pid <= 0 || stack.tid <= 0 || stack.frames.len > stack_limit
		|| stack.status !in ['sampled', 'running', 'unavailable']
		|| (stack.status == 'sampled') != (stack.frames.len > 0) {
		return error('invalid version 1 stack report')
	}
}

fn parse_stack(data string) !Stack {
	stack := json2.decode[Stack](data) or { return error('invalid stack JSON') }
	validate_stack(stack)!
	return stack
}

fn symbolize_frames(args []string, frame_text []string, source_lines bool) ![]Frame {
	map_bytes := pinned_bytes(args[0], args[1], maps_limit, 'maps')!
	mappings := parse_maps(map_bytes.bytestr())!
	mut frames := []Frame{cap: frame_text.len}
	mut addresses := []u64{cap: frame_text.len}
	mut indexes := []int{cap: frame_text.len}
	for frame in frame_text {
		address := frame_address(frame)!
		index := mapping_index(mappings, address)
		addresses << address
		indexes << index
		frames << Frame{
			address: frame
			status:  if index >= 0 && mappings[index].file_backed() {
				'object_missing'
			} else {
				'unmapped'
			}
		}
	}
	mut used := map[string]bool{}
	for at := 2; at < args.len; at += 3 {
		mapped := args[at]
		if mapped in used { return error('duplicate mapped object') }
		used[mapped] = true
		check_artifact_mapping(mappings, mapped)!
		data := pinned_bytes(args[at + 1], args[at + 2], elf_limit, 'ELF object')!
		image := parse_elf(data)!
		mut source_frames := []int{}
		mut source_addresses := []u64{}
		for i, index in indexes {
			if index < 0 || mappings[index].path != mapped || !mappings[index].file_backed() {
				continue
			}
			object_address := image.object_address(mappings[index], addresses[i])!
			if source_lines {
				source_frames << i
				source_addresses << object_address
			}
			frames[i].image_sha256 = args[at + 2]
			frames[i].object_address = '0x${object_address:x}'
			found := image.find_function(object_address)!
			if found.name != '' {
				frames[i].status = 'symbolized'
				frames[i].function = found.name
				frames[i].function_offset = '0x${object_address - found.start:x}'
			} else {
				frames[i].status = 'symbol_missing'
			}
		}
		if source_frames.len > 0 {
			debug := image.debug_sections()!
			for i, source in debug.source_locations(source_addresses)! {
				if source.file != '' { frames[source_frames[i]].source = source }
			}
		}
	}
	return frames
}

fn symbolize(args []string, source_lines bool) !Report {
	stack_bytes := pinned_bytes(args[0], args[1], 4096, 'stack')!
	stack := parse_stack(stack_bytes.bytestr())!
	return Report{
		pid:          stack.pid
		tid:          stack.tid
		status:       stack.status
		stack_sha256: args[1]
		maps_sha256:  args[3]
		frames:       symbolize_frames(args[2..], stack.frames, source_lines)!
	}
}

enum ResolutionMode {
	stack
	observation
	profile
	crash
}

fn usage() {
	eprintln('usage: vinix-stack-symbolize [--source-lines] [--observation | --profile | --crash ACCOUNTING_ID] REPORT_JSON REPORT_SHA256 MAPS MAPS_SHA256 MAPPED_PATH ELF ELF_SHA256 [MAPPED_PATH ELF ELF_SHA256 ...]')
	exit(2)
}

fn main() {
	mut source_lines := false
	mut mode := ResolutionMode.stack
	mut accounting_id := ''
	mut first := 1
	for first < os.args.len {
		match os.args[first] {
			'--source-lines' {
				if source_lines { usage() }
				source_lines = true
			}
			'--observation', '--profile' {
				if mode != .stack { usage() }
				mode = if os.args[first] == '--profile' { .profile } else { .observation }
			}
			'--crash' {
				if mode != .stack || first + 1 >= os.args.len { usage() }
				mode = .crash
				first++
				accounting_id = os.args[first]
			}
			else { break }
		}
		first++
	}
	args := os.args[first..]
	if args.len < 7 || (args.len - 4) % 3 != 0 || args.len > 4 + 3 * stack_limit {
		usage()
	}
	output := resolution_json(args, source_lines, mode, accounting_id) or {
		eprintln('vinix-stack-symbolize: ${err.msg()}')
		exit(1)
	}
	println(output)
}

fn resolution_json(args []string, source_lines bool, mode ResolutionMode, accounting_id string) !string {
	match mode {
		.stack { return json2.encode(symbolize(args, source_lines)!) }
		.observation { return json2.encode(symbolize_observation(args, source_lines)!) }
		.profile { return json2.encode(stack_profile(symbolize_observation(args, source_lines)!)!) }
		.crash { return json2.encode(symbolize_crash(args, source_lines, accounting_id)!) }
	}
}
