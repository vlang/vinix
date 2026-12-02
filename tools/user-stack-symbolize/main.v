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

fn parse_stack(data string) !Stack {
	stack := json2.decode[Stack](data) or { return error('invalid stack JSON') }
	if stack.version != 1 || stack.pid <= 0 || stack.tid <= 0 || stack.frames.len > stack_limit
		|| stack.status !in ['sampled', 'running', 'unavailable']
		|| (stack.status == 'sampled') != (stack.frames.len > 0) {
		return error('invalid version 1 stack report')
	}
	return stack
}

fn symbolize(args []string, source_lines bool) !Report {
	stack_bytes := pinned_bytes(args[0], args[1], 4096, 'stack')!
	stack := parse_stack(stack_bytes.bytestr())!
	map_bytes := pinned_bytes(args[2], args[3], maps_limit, 'maps')!
	mappings := parse_maps(map_bytes.bytestr())!
	mut frames := []Frame{cap: stack.frames.len}
	mut addresses := []u64{cap: stack.frames.len}
	mut indexes := []int{cap: stack.frames.len}
	for frame in stack.frames {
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
	for at := 4; at < args.len; at += 3 {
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
	return Report{
		pid:          stack.pid
		tid:          stack.tid
		status:       stack.status
		stack_sha256: args[1]
		maps_sha256:  args[3]
		frames:       frames
	}
}

fn main() {
	source_lines := os.args.len > 1 && os.args[1] == '--source-lines'
	args := if source_lines { os.args[2..] } else { os.args[1..] }
	if args.len < 7 || (args.len - 4) % 3 != 0 || args.len > 4 + 3 * stack_limit {
		eprintln('usage: vinix-stack-symbolize [--source-lines] STACK_JSON STACK_SHA256 MAPS MAPS_SHA256 MAPPED_PATH ELF ELF_SHA256 [MAPPED_PATH ELF ELF_SHA256 ...]')
		exit(2)
	}
	report := symbolize(args, source_lines) or {
		eprintln('vinix-stack-symbolize: ${err.msg()}')
		exit(1)
	}
	println(json2.encode(report))
}
