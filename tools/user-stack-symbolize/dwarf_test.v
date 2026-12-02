// SPDX-License-Identifier: GPL-2.0-or-later
module main

import encoding.hex

fn dwarf4_line_unit(program []u8) []u8 {
	// One directory and one file, followed by the supplied line program.
	header := [u8(1), 1, 1, 0xfb, 14, 13, 0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1,
		...'src\x00\x00fixture.v\x00\x01\x00\x00\x00'.bytes()]
	length := 6 + header.len + program.len
	return [u8(length), 0, 0, 0, 4, 0, u8(header.len), 0, 0, 0, ...header, ...program]
}

fn test_dwarf_uses_half_open_rows_and_keeps_last_row_at_duplicate_address() ! {
	program := hex.decode('0009020010000000000000010303050701020401037d010204000101')!
	debug := DebugSections{ line: dwarf4_line_unit(program) }
	assert debug.source_locations([u64(0xfff), 0x1000, 0x1003, 0x1004, 0x1007, 0x1008])! == [
		SourceLocation{},
		SourceLocation{'src/fixture.v', 4, 7},
		SourceLocation{'src/fixture.v', 4, 7},
		SourceLocation{'src/fixture.v', 1, 7},
		SourceLocation{'src/fixture.v', 1, 7},
		SourceLocation{},
	]
	assert debug.source_locations([u64(0x1004), 0xfff, 0x1000, 0x1000])! == [
		SourceLocation{'src/fixture.v', 1, 7},
		SourceLocation{},
		SourceLocation{'src/fixture.v', 4, 7},
		SourceLocation{'src/fixture.v', 4, 7},
	]
}

fn test_dwarf_refuses_bad_line_program_bounds_and_leb_overflow() ! {
	for encoded in [
		'000902001000000000000001', // missing end_sequence
		'0009020010000000000000010001', // missing extended opcode
		'0280808080808080808002', // unsigned operand exceeds 64 bits
		'038080808080808080807e', // signed operand exceeds 64 bits
	] {
		debug := DebugSections{ line: dwarf4_line_unit(hex.decode(encoded)!) }
		debug.source_locations([u64(0x1000)]) or { continue }
		assert false, 'accepted invalid DWARF line program'
	}
}

fn test_dwarf_refuses_conflicting_sequences() ! {
	first := dwarf4_line_unit(hex.decode('0009020010000000000000010204000101')!)
	second := dwarf4_line_unit(hex.decode('00090200100000000000000301010204000101')!)
	debug := DebugSections{ line: [...first, ...second] }
	debug.source_locations([u64(0x1000)]) or {
		assert err.msg() == 'address has conflicting DWARF source locations'
		return
	}
	assert false, 'accepted conflicting DWARF line ranges'
}

fn test_dwarf_ignores_discarded_linker_sequences() ! {
	program := hex.decode('000902ffffffffffffffff0102040001010009020010000000000000010204000101')!
	debug := DebugSections{ line: dwarf4_line_unit(program) }
	assert debug.source_locations([u64(0x1000), ~u64(0)])! == [
		SourceLocation{'src/fixture.v', 1, 0},
		SourceLocation{},
	]
}

fn test_dwarf5_paths_use_the_compilation_directory_and_limit_expansion() ! {
	mut header := LineHeader{
		version: 5
		dirs:    ['/build/tree', 'src', '/other']
		files:   [LineEntry{ path: '/direct.v' }, LineEntry{ path: 'relative.v', dir: 1 },
			LineEntry{ path: 'absolute-dir.v', dir: 2 }]
	}
	mut budget := PathBudget{}
	assert header.location(LineState{}, mut budget)!.file == '/build/tree/src/relative.v'
	assert header.location(LineState{ file: 0 }, mut budget)!.file == '/direct.v'
	assert header.location(LineState{ file: 2 }, mut budget)!.file == '/other/absolute-dir.v'
	budget.bytes = line_path_budget
	assert header.location(LineState{}, mut budget)!.file == '/build/tree/src/relative.v'
	budget.read('repeat.v\x00'.bytes(), 0) or {
		assert err.msg().contains('byte budget')
		return
	}
	assert false, 'accepted a path beyond the byte budget'
}
