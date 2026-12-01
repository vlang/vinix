// SPDX-License-Identifier: GPL-2.0-or-later
module vsource

// Keep the normalized path separate from the compiler's real file identity.
// Only generated names use it, so imports, cache lookups, and diagnostics
// can continue resolving files by their actual paths.
const project_source_identity = "
const reproducible_source_prefix = project_source_prefix()

fn project_source_prefix() string {
	if os.getenv('SOURCE_DATE_EPOCH') == '' {
		return ''
	}
	directory := os.getwd()
	if directory == '' {
		return ''
	}
	return os.real_path(directory).trim_right(os.path_separator) + os.path_separator
}

pub fn generated_source_name(path string) string {
	if reproducible_source_prefix != '' && path.starts_with(reproducible_source_prefix) {
		return path[reproducible_source_prefix.len..]
	}
	return path
}
"

pub fn reproducible_identifiers(paths string, parser string) !(string, string) {
	path_anchor := 'import v.token\n'
	discard_anchor := 'hash.sum64_string(file.name, 0)'
	// Older compiler snapshots had anonymous aggregates but did not yet
	// derive discarded bindings from a filename hash.
	mut normalized_paths := if paths.contains('pub fn (a &FlatAst) discard_name(') {
		replace_one(paths, discard_anchor, 'hash.sum64_string(generated_source_name(file.name), 0)')!
	} else {
		paths
	}
	anchor := if normalized_paths.contains(path_anchor) { path_anchor } else { 'import os\n' }
	normalized_paths = replace_one(normalized_paths, anchor, anchor + project_source_identity)!
	aggregate := 'local_type_scope_part(p.cur_file)}_\${p.anonymous_struct_count}'
	normalized_parser := replace_one(parser, aggregate,
		'local_type_scope_part(flat.generated_source_name(p.cur_file))}_\${p.anonymous_struct_count}')!
	return normalized_paths, normalized_parser
}
