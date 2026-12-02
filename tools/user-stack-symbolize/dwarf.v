// SPDX-License-Identifier: GPL-2.0-or-later
module main

import encoding.utf8

const line_section_limit = 32 * 1024 * 1024
const line_entry_limit = 16384
const line_path_budget = 8 * 1024 * 1024

struct DebugSections {
mut:
	line         []u8
	line_strings []u8
	strings      []u8
}

struct SourceLocation {
	file   string
	line   u32
	column u32
}

struct LineTarget {
	address u64
	index   int
}

struct LineReader {
	data []u8
mut:
	pos int
}

fn (mut r LineReader) take(width u64) ![]u8 {
	if width > u64(r.data.len - r.pos) { return error('truncated DWARF line data') }
	start := r.pos
	r.pos += int(width)
	return r.data[start..r.pos]
}

fn (mut r LineReader) uint(width u64) !u64 {
	return little_endian(r.take(width)!)
}

fn (mut r LineReader) leb(signed bool) !u64 {
	mut n := u64(0)
	for shift := 0; shift < 64; shift += 7 {
		b := r.uint(1)!
		if shift == 63 && ((signed && b !in [u64(0), 0x7f]) || (!signed && b > 1)) {
			return error('DWARF line operand overflows 64 bits')
		}
		n |= (b & 127) << shift
		if b < 128 {
			if signed && b & 64 != 0 && shift < 63 { n |= ~u64(0) << (shift + 7) }
			return n
		}
	}
	return error('unterminated DWARF line operand')
}

fn (mut r LineReader) text() !string {
	start := r.pos
	for r.pos < r.data.len && r.pos - start <= 4096 {
		if r.data[r.pos] == 0 {
			value := r.data[start..r.pos].bytestr()
			r.pos++
			if !utf8.validate_str(value) || value.bytes().any(it < 32 || it == 127) {
				return error('invalid DWARF source path')
			}
			return value
		}
		r.pos++
	}
	return error('unterminated or oversized DWARF source path')
}

struct LineEntry {
mut:
	path    string
	dir     u64
	display string
}

struct EntryFormat {
	content u64
	form    u64
}

struct PathBudget {
mut:
	bytes int
}

fn (mut budget PathBudget) charge(path string) ! {
	budget.bytes += path.len + 1
	if budget.bytes > line_path_budget {
		return error('DWARF source paths exceed their byte budget')
	}
}

fn (mut budget PathBudget) read(data []u8, offset u64) !string {
	if offset >= u64(data.len) { return error('invalid DWARF string offset') }
	mut r := LineReader{ data: data, pos: int(offset) }
	path := r.text()!
	budget.charge(path)!
	return path
}

fn line_entries(mut r LineReader, debug DebugSections, offset_width u64, mut budget PathBudget) ![]LineEntry {
	mut formats := []EntryFormat{}
	fields := r.uint(1)!
	if fields > 16 { return error('too many DWARF line entry fields') }
	for _ in 0 .. fields {
		content := r.leb(false)!
		if formats.any(it.content == content) { return error('duplicate DWARF line entry field') }
		formats << EntryFormat{content, r.leb(false)!}
	}
	count := r.leb(false)!
	if count > line_entry_limit || (count != 0 && formats.len == 0) {
		return error('invalid DWARF file or directory entry count')
	}
	mut entries := []LineEntry{cap: int(count)}
	for _ in 0 .. count {
		mut entry := LineEntry{}
		for format in formats {
			match format.form {
				0x08 { // string
					path := r.text()!
					if format.content == 1 { entry.path = path }
				}
				0x0e, 0x1f { // strp, line_strp
					offset := r.uint(offset_width)!
					if format.content == 1 {
						strings := if format.form == 0x0e {
							debug.strings
						} else {
							debug.line_strings
						}
						entry.path = budget.read(strings, offset)!
					}
				}
				0x0b, 0x05, 0x06, 0x07, 0x0f { // data1, data2, data4, data8, udata
					number := match format.form {
						0x0b { r.uint(1)! }
						0x05 { r.uint(2)! }
						0x06 { r.uint(4)! }
						0x07 { r.uint(8)! }
						else { r.leb(false)! }
					}
					if format.content == 2 { entry.dir = number }
				}
				0x09 { r.take(r.leb(false)!)! } // block
				0x1e { r.take(16)! } // data16, e.g. a source file checksum
				else { return error('unsupported DWARF line entry form') }
			}
		}
		if entry.path == '' { return error('DWARF line entry has no source path') }
		entries << entry
	}
	return entries
}

fn legacy_file(mut r LineReader) !LineEntry {
	path := r.text()!
	if path == '' { return LineEntry{} }
	dir := r.leb(false)!
	r.leb(false)! // modification time
	r.leb(false)! // file length
	return LineEntry{ path: path, dir: dir }
}

struct LineHeader {
	version   u64
	step      u64
	line_base i64
	span      u64
	opcodes   []u8
	dirs      []string
mut:
	files []LineEntry
}

fn line_header(mut r LineReader, debug DebugSections, version u64, offset_width u64, mut budget PathBudget) !LineHeader {
	if version == 5 && (r.uint(1)! != 8 || r.uint(1)! != 0) {
		return error('unsupported DWARF line address format')
	}
	header_width := r.uint(offset_width)!
	mut h := LineReader{ data: r.take(header_width)! }
	step := h.uint(1)!
	if step == 0 || h.uint(1)! != 1 {
		return error('unsupported DWARF line instruction size')
	}
	h.uint(1)! // initial is_stmt
	line_base := i64(i8(h.uint(1)!))
	span := h.uint(1)!
	base := h.uint(1)!
	if span == 0 || base < 13 { return error('invalid DWARF line opcode format') }
	opcodes := h.take(base - 1)!
	if opcodes[..12] != [u8(0), 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1] {
		return error('invalid DWARF standard line opcode lengths')
	}
	mut dirs := []string{}
	mut files := []LineEntry{}
	if version == 5 {
		dirs = line_entries(mut h, debug, offset_width, mut budget)!.map(it.path)
		files = line_entries(mut h, debug, offset_width, mut budget)!
	} else {
		dirs << '' // DWARF 4 compilation directory is implicit
		files << LineEntry{} // DWARF 4 file names begin at index 1
		for path := h.text()!; path != ''; path = h.text()! {
			if dirs.len == line_entry_limit { return error('too many DWARF directories') }
			dirs << path
		}
		for file := legacy_file(mut h)!; file.path != ''; file = legacy_file(mut h)! {
			if files.len == line_entry_limit { return error('too many DWARF files') }
			files << file
		}
	}
	if h.pos != h.data.len { return error('unexpected bytes in DWARF line header') }
	return LineHeader{version, step, line_base, span, opcodes, dirs, files}
}

struct LineState {
mut:
	address   u64
	file      u64 = 1
	line      i64 = 1
	column    u32
	tombstone bool
}

fn (mut s LineState) advance(operations u64, step u64) ! {
	if s.tombstone { return }
	if operations > (~u64(0) - s.address) / step { return error('DWARF line address overflow') }
	s.address += operations * step
}

fn (mut s LineState) adjust_line(delta i64) ! {
	if delta < -s.line || delta > i64(max_u32) - s.line {
		return error('invalid DWARF line number')
	}
	s.line += delta
}

fn source_path(directory string, name string) string {
	return if directory == '' || name.starts_with('/') {
		name
	} else {
		directory.trim_right('/') + '/' + name
	}
}

fn (mut h LineHeader) location(s LineState, mut budget PathBudget) !SourceLocation {
	if s.line == 0 { return SourceLocation{} }
	if s.file >= u64(h.files.len) { return error('invalid DWARF file index') }
	entry := h.files[s.file]
	if entry.path == '' { return SourceLocation{} }
	if entry.display != '' { return SourceLocation{entry.display, u32(s.line), s.column} }
	path := if entry.path.starts_with('/') {
		entry.path
	} else {
		if entry.dir >= u64(h.dirs.len) { return error('invalid DWARF directory index') }
		mut dir := h.dirs[entry.dir]
		if h.version == 5 && entry.dir != 0 { dir = source_path(h.dirs[0], dir) }
		source_path(dir, entry.path)
	}
	if path.len > 4096 { return error('oversized DWARF source path') }
	budget.charge(path)!
	h.files[s.file].display = path
	return SourceLocation{path, u32(s.line), s.column}
}

fn apply_line_row(previous LineState, end u64, mut header LineHeader, targets []LineTarget, mut found []SourceLocation, mut budget PathBudget) ! {
	if end < previous.address { return error('decreasing DWARF line address') }
	mut first := 0
	mut last := targets.len
	for first < last {
		middle := first + (last - first) / 2
		if targets[middle].address < previous.address {
			first = middle + 1
		} else {
			last = middle
		}
	}
	if first == targets.len || targets[first].address >= end { return }
	location := header.location(previous, mut budget)!
	if location.file == '' { return }
	for target in targets[first..] {
		if target.address >= end { break }
		i := target.index
		if found[i].file != '' && found[i] != location {
			return error('address has conflicting DWARF source locations')
		}
		found[i] = location
	}
}

fn extended_line(mut r LineReader, mut header LineHeader, mut state LineState) !bool {
	length := r.leb(false)!
	mut op := LineReader{ data: r.take(length)! }
	code := op.uint(1)!
	match code {
		1 {} // end_sequence
		2 {
			state.address = op.uint(8)!
			// Linkers use the all-ones address for discarded code.
			state.tombstone = state.address == ~u64(0)
		}
		3 {
			if header.version == 5 || header.files.len == line_entry_limit {
				return error('invalid DWARF define_file opcode')
			}
			file := legacy_file(mut op)!
			if file.path == '' { return error('missing DWARF define_file path') }
			header.files << file
		}
		4 { op.leb(false)! } // discriminator
		else { return false } // skip vendor extensions using their encoded extent
	}
	if op.pos != op.data.len { return error('invalid DWARF extended line opcode length') }
	return code == 1
}

fn standard_line(op u64, mut r LineReader, h LineHeader, mut s LineState) ! {
	match op {
		2 { s.advance(r.leb(false)!, h.step)! }
		3 { s.adjust_line(i64(r.leb(true)!))! }
		4 { s.file = r.leb(false)! }
		5 {
			column := r.leb(false)!
			if column > max_u32 { return error('invalid DWARF column number') }
			s.column = u32(column)
		}
		8 { s.advance((255 - u64(h.opcodes.len) - 1) / h.span, h.step)! }
		9 { s.advance(r.uint(2)!, 1)! }
		else {
			for _ in 0 .. h.opcodes[op - 1] { r.leb(false)! }
		}
	}
}

fn read_line_program(mut r LineReader, mut header LineHeader, targets []LineTarget, mut found []SourceLocation, mut budget PathBudget) ! {
	mut state := LineState{}
	mut previous := LineState{}
	mut has_row := false
	mut in_sequence := false
	opcode_base := u64(header.opcodes.len) + 1
	for r.pos < r.data.len {
		op := r.uint(1)!
		in_sequence = true
		if op == 0 {
			if extended_line(mut r, mut header, mut state)! {
				if has_row {
					apply_line_row(previous, state.address, mut header, targets, mut found, mut budget)!
				}
				state = LineState{}
				has_row = false
				in_sequence = false
			}
			if state.tombstone { has_row = false }
			continue
		}
		if op >= opcode_base {
			adjusted := op - opcode_base
			state.advance(adjusted / header.span, header.step)!
			state.adjust_line(header.line_base + i64(adjusted % header.span))!
		} else if op != 1 {
			standard_line(op, mut r, header, mut state)!
			continue
		}
		if state.tombstone { continue }
		if has_row {
			apply_line_row(previous, state.address, mut header, targets, mut found, mut budget)!
		}
		previous = state
		has_row = true
	}
	if in_sequence { return error('unterminated DWARF line sequence') }
}

fn (debug DebugSections) source_locations(addresses []u64) ![]SourceLocation {
	if debug.line.len > line_section_limit { return error('DWARF line section is oversized') }
	mut targets := []LineTarget{cap: addresses.len}
	for index, address in addresses { targets << LineTarget{address, index} }
	targets.sort(a.address < b.address)
	mut found := []SourceLocation{len: addresses.len}
	mut r := LineReader{ data: debug.line }
	mut budget := PathBudget{}
	for r.pos < r.data.len {
		mut size := r.uint(4)!
		offset_width := if size == 0xffffffff { u64(8) } else { u64(4) }
		if offset_width == 8 { size = r.uint(8)! }
		mut unit := LineReader{ data: r.take(size)! }
		version := unit.uint(2)!
		if version !in [u64(4), 5] { continue }
		mut header := line_header(mut unit, debug, version, offset_width, mut budget)!
		read_line_program(mut unit, mut header, targets, mut found, mut budget)!
	}
	return found
}
