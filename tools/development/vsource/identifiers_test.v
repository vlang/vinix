// SPDX-License-Identifier: GPL-2.0-or-later
module vsource

import os
import sourcecommand

const save_paths = "module flat\n\nimport os\nimport hash\nimport v.token\n\npub fn (a &FlatAst) discard_name(pos token.Pos) string {\n\treturn '_\${hash.sum64_string(file.name, 0)}_\${pos.offset}'\n}\n"
const save_parser = "name := '\${name_prefix}_\${local_type_scope_part(p.cur_file)}_\${p.anonymous_struct_count}'"

fn test_source_identifier_patch_changes_only_generated_names() {
	paths, parser := reproducible_identifiers(save_paths, save_parser)!
	assert paths.contains("os.getenv('SOURCE_DATE_EPOCH')")
	assert paths.contains('os.real_path(directory).trim_right(os.path_separator) + os.path_separator')
	assert paths.contains('hash.sum64_string(generated_source_name(file.name), 0)')
	assert parser == "name := '\${name_prefix}_\${local_type_scope_part(flat.generated_source_name(p.cur_file))}_\${p.anonymous_struct_count}'"
	historical, _ := reproducible_identifiers('module flat\n\nimport os\n', save_parser)!
	assert historical.contains('pub fn generated_source_name(')
	assert !historical.contains('discard_name(')
}

fn test_source_identifier_patch_rejects_changed_or_ambiguous_anchors() {
	for changed_paths in ['', save_paths + save_paths,
		save_paths.replace('file.name, 0', 'file.name, 1')] {
		if _, _ := reproducible_identifiers(changed_paths, save_parser) {
			assert false, 'unsupported compiler path layout accepted'
		}
	}
	for changed_parser in ['', save_parser + save_parser] {
		if _, _ := reproducible_identifiers(save_paths, changed_parser) {
			assert false, 'unsupported compiler parser layout accepted'
		}
	}
}

fn test_generated_source_names_are_relative_only_in_reproducible_projects() {
	root := os.real_path(sourcecommand.temporary('vinix-v-source-identity')!)
	defer { os.rmdir_all(root) or {} }
	project := os.join_path(root, 'project')
	os.mkdir(project)!
	program := os.join_path(root, 'main.v')
	probe := os.join_path(root, 'probe')
	os.write_file(program, 'module main\nimport os\n' + project_source_identity +
		'\nfn main() { for path in os.args[1..] { println(generated_source_name(path)) } }\n')!
	mut env := os.environ()
	env.delete('SOURCE_DATE_EPOCH')
	compiled := sourcecommand.capture([@VEXE, '-cc', 'cc', '-o', probe, program], env, 60,
		65536, unsafe { nil })!
	assert compiled.status == 0, compiled.stderr
	inside := os.join_path(project, 'module', 'source.v')
	sibling := os.join_path(root, 'project-copy', 'module', 'source.v')
	argv := [probe, inside, sibling]
	ordinary := sourcecommand.capture_in(argv, env, project, false, unsafe { nil }, '')!
	assert ordinary.status == 0, ordinary.stderr
	assert ordinary.stdout.split_into_lines() == [inside, sibling]
	env['SOURCE_DATE_EPOCH'] = '1700000000'
	reproducible := sourcecommand.capture_in(argv, env, project, false, unsafe { nil }, '')!
	assert reproducible.status == 0, reproducible.stderr
	assert reproducible.stdout.split_into_lines() == [
		os.join_path('module', 'source.v'),
		sibling,
	]
}
