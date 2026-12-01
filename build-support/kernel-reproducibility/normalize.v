// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import strings

const discard_prefix = '__discard_'

// V uses an absolute source path's hash in generated names for ignored
// locals. Number the source hashes in order of occurrence and retain both
// span offsets. All uses of a local keep the same name.
fn normalize_discard_names(source string) string {
	mut result := strings.new_builder(source.len)
	mut source_ids := map[string]int{}
	mut unchanged := 0
	mut pos := 0
	for pos < source.len {
		next := skip_c_literal_or_comment(source, pos)
		if next > pos {
			pos = next
			continue
		}
		if !is_c_identifier_byte(source[pos]) {
			pos++
			continue
		}
		start := pos
		for pos < source.len && is_c_identifier_byte(source[pos]) {
			pos++
		}
		if source[start] != `_` || pos - start <= discard_prefix.len {
			continue
		}
		name := source[start..pos]
		if !name.starts_with(discard_prefix) {
			continue
		}
		parts := name[discard_prefix.len..].split('_')
		if parts.len != 3 || !is_decimal(parts[0]) || !is_decimal(parts[1])
			|| !is_decimal(parts[2]) {
			continue
		}
		hash := parts[0]
		if hash !in source_ids {
			source_ids[hash] = source_ids.len + 1
		}
		result.write_string(source[unchanged..start])
		result.write_string('${discard_prefix}${source_ids[hash]}_${parts[1]}_${parts[2]}')
		unchanged = pos
	}
	result.write_string(source[unchanged..])
	return result.str()
}

fn is_decimal(value string) bool {
	if value.len == 0 {
		return false
	}
	for i in 0 .. value.len {
		if !value[i].is_digit() {
			return false
		}
	}
	return true
}

fn is_c_identifier_byte(value u8) bool {
	return value.is_alnum() || value == `_`
}

fn skip_c_literal_or_comment(source string, start int) int {
	quote := source[start]
	if quote == `"` || quote == `'` {
		mut pos := start + 1
		for pos < source.len {
			if source[pos] == `\\` {
				pos += 2
				continue
			}
			if source[pos] == quote {
				return pos + 1
			}
			pos++
		}
		return source.len
	}
	if quote == `/` && start + 1 < source.len {
		match source[start + 1] {
			`/` {
				end := source.index_after('\n', start + 2) or { return source.len }
				return end + 1
			}
			`*` {
				end := source.index_after('*/', start + 2) or { return source.len }
				return end + 2
			}
			else {}
		}
	}
	return start
}

fn main() {
	if os.args.len != 3 {
		eprintln('Usage: normalize SOURCE.c OUTPUT.c')
		exit(2)
	}
	source := os.read_file(os.args[1]) or {
		eprintln(err)
		exit(1)
	}
	os.write_file(os.args[2], normalize_discard_names(source)) or {
		eprintln(err)
		exit(1)
	}
}
