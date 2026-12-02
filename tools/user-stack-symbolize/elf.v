// SPDX-License-Identifier: GPL-2.0-or-later
module main

import encoding.utf8

const elf_program_size = 56
const elf_section_size = 64
const elf_symbol_size = 24

struct Load {
	offset  u64
	address u64
	filesz  u64
}

struct Section {
	name_offset u64
	kind    u64
	flags   u64
	address u64
	offset  u64
	size    u64
	link    u64
	entsize u64
}

struct Elf {
	data      []u8
	fixed     bool
	page_size u64
	loads     []Load
	sections  []Section
}

struct Symbol {
	name  string
	start u64
	size  u64
}

fn little_endian(bytes []u8) u64 {
	mut value := u64(0)
	for i, byte in bytes { value |= u64(byte) << (i * 8) }
	return value
}

fn within(offset u64, size u64, limit u64) bool {
	return offset <= limit && size <= limit - offset
}

fn elf_item(data []u8, offset u64, width int, index int) []u8 {
	// The table's caller verifies its complete extent before selecting a row.
	start := int(offset) + index * width
	return data[start..start + width]
}

fn parse_loads(data []u8, page_size u64) ![]Load {
	offset := little_endian(data[32..40])
	count := little_endian(data[56..58])
	if count == 0 || count > 4096 || little_endian(data[54..56]) != elf_program_size
		|| !within(offset, count * elf_program_size, u64(data.len)) {
		return error('invalid ELF program header table')
	}
	mut loads := []Load{}
	for i in 0 .. int(count) {
		program := elf_item(data, offset, elf_program_size, i)
		// PT_LOAD and PF_X identify an executable file-backed segment.
		if little_endian(program[..4]) != 1 || program[4] & 1 == 0 { continue }
		file_offset := little_endian(program[8..16])
		address := little_endian(program[16..24])
		filesz := little_endian(program[32..40])
		memsz := little_endian(program[40..48])
		if !within(file_offset, filesz, u64(data.len)) || filesz > memsz
			|| memsz > ~u64(0) - address || (file_offset % page_size) != (address % page_size) {
			return error('invalid executable ELF load segment')
		}
		if filesz > 0 { loads << Load{file_offset, address, filesz} }
	}
	if loads.len == 0 { return error('ELF has no executable file-backed load segment') }
	return loads
}

fn parse_sections(data []u8) ![]Section {
	offset := little_endian(data[40..48])
	count := little_endian(data[60..62])
	if offset == 0 && count == 0 { return []Section{} }
	if count == 0 || count > 4096 || little_endian(data[58..60]) != elf_section_size
		|| !within(offset, count * elf_section_size, u64(data.len)) {
		return error('invalid or unsupported ELF section header table')
	}
	mut sections := []Section{cap: int(count)}
	for i in 0 .. int(count) {
		section := elf_item(data, offset, elf_section_size, i)
		sections << Section{
			name_offset: little_endian(section[..4])
			kind:    little_endian(section[4..8])
			flags:   little_endian(section[8..16])
			address: little_endian(section[16..24])
			offset:  little_endian(section[24..32])
			size:    little_endian(section[32..40])
			link:    little_endian(section[40..44])
			entsize: little_endian(section[56..64])
		}
	}
	for section in sections {
		if section.kind !in [u64(2), 11] { continue } // SHT_SYMTAB and SHT_DYNSYM
		if section.link >= u64(sections.len) || section.entsize != elf_symbol_size
			|| section.size % elf_symbol_size != 0 || !within(section.offset, section.size, u64(data.len)) {
			return error('invalid ELF symbol table')
		}
		strings := sections[section.link]
		if strings.kind != 3 || !within(strings.offset, strings.size, u64(data.len)) {
			return error('invalid ELF symbol string table')
		}
	}
	return sections
}

fn (elf Elf) debug_sections() !DebugSections {
	if elf.sections.len == 0 { return DebugSections{} }
	index := little_endian(elf.data[62..64])
	if index == 0 { return DebugSections{} }
	if index >= u64(elf.sections.len) { return error('invalid ELF section name index') }
	names := elf.sections[index]
	if names.kind != 3 || !within(names.offset, names.size, u64(elf.data.len)) {
		return error('invalid ELF section name table')
	}
	mut debug := DebugSections{}
	mut seen := map[string]bool{}
	for section in elf.sections {
		name := elf.function_name(names, section.name_offset)!
		if name !in ['.debug_line', '.debug_line_str', '.debug_str'] { continue }
		if name in seen { return error('duplicate ELF debug section') }
		seen[name] = true
		if section.kind != 1 || !within(section.offset, section.size, u64(elf.data.len)) {
			return error('invalid ELF debug section range')
		}
		if section.flags & 0x800 != 0 { continue } // SHF_COMPRESSED
		data := elf.data[int(section.offset)..int(section.offset + section.size)]
		match name {
			'.debug_line' { debug.line = data }
			'.debug_line_str' { debug.line_strings = data }
			else { debug.strings = data }
		}
	}
	return debug
}

fn parse_elf(data []u8) !Elf {
	if data.len < 64 || data[..7] != [u8(0x7f), `E`, `L`, `F`, 2, 1, 1]
		|| little_endian(data[20..24]) != 1 || little_endian(data[52..54]) != 64 {
		return error('expected a little-endian ELF64 object')
	}
	kind := little_endian(data[16..18])
	if kind !in [u64(2), 3] { return error('ELF object must be ET_EXEC or ET_DYN') }
	page_size := match little_endian(data[18..20]) {
		62 { u64(0x1000) } // Vinix x86-64
		183 { u64(0x4000) } // Vinix AArch64
		else { return error('unsupported ELF architecture') }
	}
	return Elf{
		data:      data
		fixed:     kind == 2
		page_size: page_size
		loads:     parse_loads(data, page_size)!
		sections:  parse_sections(data)!
	}
}

fn (elf Elf) object_address(mapping Mapping, address u64) !u64 {
	if address < mapping.start || address >= mapping.end || !mapping.file_backed()
		|| mapping.start % elf.page_size != 0 || mapping.end % elf.page_size != 0
		|| mapping.offset % elf.page_size != 0 {
		return error('address is outside an aligned executable mapping')
	}
	// The mapping tells us which bytes were loaded. The PT_LOAD tells us
	// their link-time virtual address even when p_vaddr != p_offset.
	file_offset := mapping.offset + (address - mapping.start)
	mut found := false
	mut object := u64(0)
	for load in elf.loads {
		if file_offset < load.offset || file_offset - load.offset >= load.filesz { continue }
		candidate := load.address + (file_offset - load.offset)
		if address < candidate || (address - candidate) % elf.page_size != 0
			|| (elf.fixed && address != candidate) {
			continue
		}
		if found && object != candidate {
			return error('address has ambiguous executable ELF load segments')
		}
		found = true
		object = candidate
	}
	if !found { return error('address does not match an executable ELF load segment') }
	return object
}

fn (elf Elf) function_name(table Section, offset u64) !string {
	if offset >= table.size { return error('ELF function name is outside its string table') }
	start := int(table.offset + offset)
	mut end := start
	max_end := int(table.offset + table.size)
	for end < max_end && end - start <= 4096 && elf.data[end] != 0 { end++ }
	if end == max_end || end - start > 4096 { return error('unterminated ELF function name') }
	name := elf.data[start..end].bytestr()
	if !utf8.validate_str(name) || name.bytes().any(it < 32 || it == 127) {
		return error('invalid ELF function name')
	}
	return name
}

fn (elf Elf) function_is_loaded(section Section, start u64, size u64) bool {
	file_offset := section.offset + (start - section.address)
	for segment in elf.loads {
		if start >= segment.address && within(start - segment.address, size, segment.filesz)
			&& segment.offset + (start - segment.address) == file_offset {
			return true
		}
	}
	return false
}

fn (elf Elf) functions_in(table_kind u64, pc u64) !Symbol {
	mut found := Symbol{}
	for symbols in elf.sections {
		if symbols.kind != table_kind { continue }
		strings := elf.sections[symbols.link]
		for i in 0 .. int(symbols.size / elf_symbol_size) {
			entry := elf_item(elf.data, symbols.offset, elf_symbol_size, i)
			index := little_endian(entry[6..8])
			if entry[4] & 0xf != 2 || index == 0 || index >= u64(elf.sections.len) { continue }
			section := elf.sections[index]
			start := little_endian(entry[8..16])
			size := little_endian(entry[16..24])
			// A defined STT_FUNC must cover this PC and be in an executable
			// section. Zero-sized names say nothing about a function's end.
			if section.kind != 1 || section.flags & 6 != 6 || start < section.address
				|| !within(section.offset, section.size, u64(elf.data.len))
				|| !within(start - section.address, size, section.size)
				|| pc < start || pc - start >= size || !elf.function_is_loaded(section, start, size) {
				continue
			}
			name := elf.function_name(strings, little_endian(entry[..4]))!
			if name == '' { continue }
			if found.name != '' && (found.start != start || found.size != size) {
				return error('address has conflicting ELF function ranges')
			}
			// Aliases at the same exact range are equivalent for this lookup.
			if found.name == '' || name < found.name { found = Symbol{name, start, size} }
		}
	}
	return found
}

fn (elf Elf) find_function(pc u64) !Symbol {
	full := elf.functions_in(2, pc)!
	if full.name != '' { return full }
	return elf.functions_in(11, pc)
}
