// SPDX-License-Identifier: GPL-2.0-or-later
module main

fn test_maps_keeps_path_spaces_and_refuses_ambiguous_identity() ! {
	maps := parse_maps('1000-2000 r-xp 00000000 00:0f 33  /opt/work app\n2000-3000 r--p 00001000 00:0f 33 /opt/work app\n3000-4000 r-xp 00000000 00:10 33 /opt/work app\n')!
	assert maps[0].path == '/opt/work app'
	assert mapping_index(maps, 0x2000) == 1
	assert !maps[1].file_backed()
	assert mapping_index(maps, 0x4000) == -1
	check_artifact_mapping(maps, '/opt/work app') or {
		assert err.msg().contains('multiple file identities')
		return
	}
	assert false, 'accepted two file identities at one mapped path'
}

fn test_invalid_maps_are_rejected() {
	for data in [
		'1000-2000 r-xp 00000000 00:0f 33 /program',
		'1000-2000 r-xp 00000000 00:0f 18446744073709551616 /program\n',
		'1000-2000 r-xp ffffffffffffffff 00:0f 33 /program\n',
		'1000-2000 r-xp 00000000 00:0f 33 /program\n1fff-3000 r-xp 00000000 00:0f 33 /program\n',
	] {
		parse_maps(data) or { continue }
		assert false, 'accepted malformed maps'
	}
}

fn test_pie_bias_uses_file_offset_and_segment_virtual_address() ! {
	mapping := parse_mapping('40008000-4000c000 r-xp 00004000 00:0f 33 /program')!
	elf := Elf{
		page_size: 0x4000
		loads:     [Load{0x4120, 0x8120, 0x80}]
	}
	assert elf.object_address(mapping, 0x40008123)! == 0x8123
	elf.object_address(mapping, 0x40008200) or {
		assert err.msg().contains('executable ELF load segment')
		return
	}
	assert false, 'accepted an instruction outside the file-backed ELF region'
}

fn test_fixed_binary_rejects_relocated_maps() ! {
	mapping := parse_mapping('401000-402000 r-xp 00001000 00:0f 33 /program')!
	elf := Elf{
		fixed:     true
		page_size: 0x1000
		loads:     [Load{0x1000, 0x401000, 0x100}]
	}
	assert elf.object_address(mapping, 0x401001)! == 0x401001
	other := parse_mapping('402000-403000 r-xp 00001000 00:0f 33 /program')!
	elf.object_address(other, 0x402001) or {
		assert err.msg().contains('executable ELF load segment')
		return
	}
	assert false, 'accepted relocation of ET_EXEC'
}

fn test_three_compatible_stack_statuses_and_limit() ! {
	assert parse_stack('{"version":1,"pid":7,"tid":9,"status":"running","frames":[]}')!.tid == 9
	assert parse_stack('{"version":1,"pid":7,"tid":9,"status":"unavailable","frames":[]}')!.frames.len == 0
	assert parse_stack('{"version":1,"pid":7,"tid":9,"status":"sampled","frames":["0x22"]}')!.frames.len == 1
	assert frame_address('0xffffffffffffffff')! == ~u64(0)
	for data in [
		'{"pid":7,"tid":9,"status":"running","frames":[]}',
		'{"version":1,"pid":7,"tid":9,"status":"running","frames":["0x1"]}',
		'{"version":1,"pid":7,"tid":9,"status":"sampled","frames":[]}',
		'{"version":1,"pid":7,"tid":9,"status":"sampled","frames":[' + '"0x1",'.repeat(16) + '"0x1"]}',
	] {
		parse_stack(data) or { continue }
		assert false, 'accepted malformed stack JSON'
	}
}

fn test_only_bounded_utf8_names_can_be_emitted() ! {
	name := 'sample'.bytes()
	valid := Elf{ data: [...name, u8(0)] }
	assert valid.function_name(Section{ size: 7 }, 0)! == 'sample'
	for data in [[u8(0xff), 0], [u8(10), 0], [u8(`x`), `x`]] {
		elf := Elf{ data: data }
		elf.function_name(Section{ size: u64(data.len) }, 0) or { continue }
		assert false, 'accepted a malformed function name'
	}
}
