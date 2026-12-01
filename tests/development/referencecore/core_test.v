// SPDX-License-Identifier: GPL-2.0-or-later
module referencecore

import json2
import os
import tools.sourcecommand
import tools.development.devcore

fn sdk_fixture(root string) ! {
	os.mkdir_all(root + '/bin')!
	os.mkdir(root + '/lib')!
	mut header := []u8{len: 64}
	for i, byte in [u8(0x7f), `E`, `L`, `F`, 2, 1] { header[i] = byte }
	header[18] = 183
	for path in ['/bin/sqlite3', '/lib/libc.so'] {
		os.write_file_array(root + path, header)!
		os.chmod(root + path, 0o755)!
	}
}

fn test_reference_options_reject_incomplete_duplicate_and_unknown_selections() {
	assert options('', '', 'aarch64')!.root == ''
	root := sourcecommand.temporary('vinix-reference-options')!
	defer { os.rmdir_all(root) or {} }
	sdk_fixture(root)!
	assert options(root, 'sqlite', 'aarch64')!.tools['sqlite3'].sha256.len == 64
	for profile in ['sqlite,sqlite', 'sqlite,', 'python', ' sqlite'] {
		if _ := options(root, profile, 'aarch64') { assert false, 'invalid reference profile accepted' }
	}
	if _ := options(root, '', 'aarch64') { assert false }
	if _ := options('', 'sqlite', 'aarch64') { assert false }
	if _ := options(root, 'sqlite', 'x86_64') { assert false, 'wrong target accepted' }
	if _ := options(root, 'make', 'aarch64') { assert false, 'missing tools accepted' }
}

fn test_reference_tools_cannot_escape_the_sdk_or_gain_set_id_privileges() {
	root := sourcecommand.temporary('vinix-reference-links')!
	defer { os.rmdir_all(root) or {} }
	sdk_fixture(root)!
	os.chmod(root + '/bin/sqlite3', 0o4755)!
	if _ := options(root, 'sqlite', 'aarch64') { assert false, 'set-ID tool accepted' }
	os.chmod(root + '/bin/sqlite3', 0o755)!
	os.rename(root + '/bin/sqlite3', root + '/outside')!
	os.symlink('../outside', root + '/bin/sqlite3')!
	assert options(root, 'sqlite', 'aarch64')!.tools.len == 1
	os.mkdir(root + '/nested')!
	os.mkdir(root + '/nested/bin')!
	os.symlink('../../outside', root + '/nested/bin/sqlite3')!
	if _ := options(root + '/nested', 'sqlite', 'aarch64') { assert false, 'escaping tool link accepted' }
}

fn test_a_version_command_or_forged_executable_pin_cannot_qualify_a_project() {
	work := '/home/developer/reference-a/work'
	qualifier := 'a'.repeat(64)
	tool_hash := 'b'.repeat(64)
	tools := { 'node': devcore.Pin{'/opt/reference/bin/node', tool_hash} }
	outputs := {'qualification/node/project.js': 'c'.repeat(64), 'qualification/node/project.data': 'd'.repeat(64)}
	mut report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: ['node'],
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'node', status: 'passed', commands: [Command{
			argv: ['/opt/reference/bin/node', '--version'], executable_sha256: tool_hash,
			log: work + '/qualification/node/command-0.log'
		}]}]}
	if _ := verify_report(json2.encode(report), 'aarch64', ['node'], qualifier, tools, work, outputs) {
		assert false, 'version output substituted for a project'
	}
	report = Report{...report, results: [Verdict{profile: 'node', status: 'passed', commands: [Command{
		argv: ['/opt/reference/bin/node', '--jitless', 'project.js'], executable_sha256: 'c'.repeat(64),
		log: work + '/qualification/node/command-0.log'
	}]}]}
	if _ := verify_report(json2.encode(report), 'aarch64', ['node'], qualifier, tools, work, outputs) {
		assert false, 'changed tool pin accepted'
	}
	if _ := verify_report(json2.encode(report), 'x86_64', ['node'], qualifier, tools, work, outputs) {
		assert false, 'foreign architecture accepted'
	}
}

fn test_node_scripts_are_pinned_inside_the_sdk_and_use_the_pinned_interpreter() {
	root := sourcecommand.temporary('vinix-reference-node')!
	defer { os.rmdir_all(root) or {} }
	sdk_fixture(root)!
	os.rename(root + '/bin/sqlite3', root + '/bin/node')!
	os.mkdir(root + '/scripts')!
	for name in ['tsc', 'npm'] {
		os.write_file(root + '/scripts/' + name, '#!/usr/bin/env node\nprocess.exit(0)\n')!
		os.chmod(root + '/scripts/' + name, 0o755)!
		os.symlink('../scripts/' + name, root + '/bin/' + name)!
	}
	settings := options(root, 'node,typescript,npm', 'aarch64')!
	assert required_tools(settings.profiles) == ['node', 'tsc', 'npm']
	assert settings.tools['tsc'].sha256 == devcore.file_hash(root + '/scripts/tsc')!
	assert version_argv('tsc') == ['{node}', '--jitless', '{tsc}', '--version']
	assert version_argv('npm') == ['{node}', '--jitless', '{npm}', '--version']
	os.write_file(root + '/scripts/tsc', '#!/bin/sh\nexit 0\n')!
	if _ := options(root, 'typescript', 'aarch64') { assert false, 'non-JavaScript launcher accepted' }
	os.rm(root + '/bin/npm')!
	os.symlink('/usr/bin/npm', root + '/bin/npm')!
	if _ := options(root, 'npm', 'aarch64') { assert false, 'escaping JavaScript launcher accepted' }
}

fn test_npm_receipt_requires_offline_pack_install_and_execution_of_the_project() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/npm'
	bin := '/opt/reference/bin/'
	qualifier := 'a'.repeat(64)
	tool_hash := 'b'.repeat(64)
	tools := {'node': devcore.Pin{bin + 'node', tool_hash}, 'npm': devcore.Pin{bin + 'npm', 'c'.repeat(64)}}
	argv := [[bin + 'node', '--jitless', bin + 'npm', 'pack', './dependency', '--offline', '--ignore-scripts'],
		[bin + 'node', '--jitless', bin + 'npm', 'install', './vinix-local-dependency-1.0.0.tgz', '--offline', '--ignore-scripts', '--no-audit', '--no-fund'],
		[bin + 'node', '--jitless', 'project.js']]
	mut executed := []Command{}
	for i, args in argv {
		executed << Command{argv: args, executable_sha256: tool_hash, log: project + '/command-' + i.str() + '.log'}
	}
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: ['npm'],
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'npm', status: 'passed', commands: executed}]}
	mut outputs := {
		'qualification/npm/vinix-local-dependency-1.0.0.tgz': 'd'.repeat(64)
		'qualification/npm/package-lock.json': 'e'.repeat(64)
		'qualification/npm/node_modules/vinix-local-dependency/index.js': 'f'.repeat(64)
		'qualification/npm/project.js': '0'.repeat(64)
		'qualification/npm/project.data': '1'.repeat(64)
	}
	verify_report(json2.encode(report), 'aarch64', ['npm'], qualifier, tools, work, outputs)!
	mut changed := executed.clone()
	changed[1] = Command{...changed[1], argv: argv[1].filter(it != '--offline')}
	forged := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(forged), 'aarch64', ['npm'], qualifier, tools, work, outputs) {
		assert false, 'npm project accepted an online installation'
	}
	if _ := verify_report(json2.encode(report), 'aarch64', ['npm'], qualifier, {'node': tools['node']}, work, outputs) {
		assert false, 'npm project accepted an unpinned launcher'
	}
	outputs.delete('qualification/npm/package-lock.json')
	if _ := verify_report(json2.encode(report), 'aarch64', ['npm'], qualifier, tools, work, outputs) {
		assert false, 'npm project accepted missing installation evidence'
	}
}

fn test_go_receipts_require_the_trimmed_build_and_execution_of_its_exact_artifact() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/go'
	qualifier := 'a'.repeat(64)
	tool_hash := 'b'.repeat(64)
	artifact := 'c'.repeat(64)
	tools := { 'go': devcore.Pin{'/opt/reference/bin/go', tool_hash} }
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: ['go'],
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'go', status: 'passed', commands: [
			Command{argv: ['/opt/reference/bin/go', 'build', '-trimpath', '-buildvcs=false', '-o', 'project', 'main.go'],
				executable_sha256: tool_hash, log: project + '/command-0.log'},
			Command{argv: [project + '/project'], executable_sha256: artifact, log: project + '/command-1.log'}
		]}]}
	outputs := { 'qualification/go/project': artifact }
	verify_report(json2.encode(report), 'aarch64', ['go'], qualifier, tools, work, outputs)!
	mut changed := report.results[0].commands.clone()
	changed[0] = Command{...changed[0], argv: ['/opt/reference/bin/go', 'version']}
	forged := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(forged), 'aarch64', ['go'], qualifier, tools, work, outputs) {
		assert false, 'Go version substituted for a native project build'
	}
	if _ := verify_report(json2.encode(report), 'aarch64', ['go'], qualifier, tools, work, {}) {
		assert false, 'execution accepted without a recorded Go artifact'
	}
}

fn test_java_receipts_require_compilation_deterministic_packing_and_jar_execution() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/java'
	qualifier := 'a'.repeat(64)
	mut tools := map[string]devcore.Pin{}
	for name in ['java', 'javac', 'jar'] { tools[name] = devcore.Pin{'/opt/reference/bin/' + name, 'b'.repeat(64)} }
	argv := [[tools['java'].path, '--version'], [tools['javac'].path, '--version'], [tools['jar'].path, '--version'],
		[tools['javac'].path, 'Project.java'],
		[tools['jar'].path, '--create', '--date=2023-11-14T22:13:20Z', '--file', 'project.jar', '--main-class', 'Project', 'Project.class'],
		[tools['java'].path, '-jar', 'project.jar']]
	mut executed := []Command{}
	for i, args in argv { executed << Command{argv: args, executable_sha256: 'b'.repeat(64), log: project + '/command-' + i.str() + '.log'} }
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: ['java'],
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'java', status: 'passed', commands: executed}]}
	outputs := {'qualification/java/Project.class': 'c'.repeat(64), 'qualification/java/project.jar': 'd'.repeat(64),
		'qualification/java/project.data': 'e'.repeat(64)}
	verify_report(json2.encode(report), 'aarch64', ['java'], qualifier, tools, work, outputs)!
	if _ := verify_report(json2.encode(report), 'aarch64', ['java'], qualifier, tools, work, {}) {
		assert false, 'Java run accepted without its produced class and JAR pins'
	}
	for replacement in [[tools['jar'].path, '--create', '--file', 'project.jar', '--main-class', 'Project', 'Project.class'],
		[tools['jar'].path, '--version']] {
		mut changed := executed.clone()
		changed[4] = Command{...changed[4], argv: replacement}
		forged := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
		if _ := verify_report(json2.encode(forged), 'aarch64', ['java'], qualifier, tools, work, outputs) {
			assert false, 'incomplete or changing JAR build accepted'
		}
	}
	mut changed := executed.clone()
	changed[5] = Command{...changed[5], executable_sha256: 'c'.repeat(64)}
	forged := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(forged), 'aarch64', ['java'], qualifier, tools, work, outputs) {
		assert false, 'changed JVM pin accepted'
	}
	mut requested := executed.clone()
	for i in 0 .. requested.len { requested[i] = Command{...requested[i], environment_overrides: {'VINIX_ALLOW_WX': '1'}} }
	approved := Report{...report, jit_requested: true, results: [Verdict{...report.results[0], commands: requested}]}
	verify_report_jit(json2.encode(approved), 'aarch64', ['java'], qualifier, tools, work, outputs, true)!
	if _ := verify_report(json2.encode(approved), 'aarch64', ['java'], qualifier, tools, work, outputs) {
		assert false, 'JIT request accepted without the selected authorization workflow'
	}
	if _ := verify_report_jit(json2.encode(report), 'aarch64', ['java'], qualifier, tools, work, outputs, true) {
		assert false, 'JIT report accepted without the actual requested child environments'
	}
}

fn test_cargo_reference_requires_the_offline_locked_build_test_and_linker_pin() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/cargo'
	qualifier := 'a'.repeat(64)
	tool_hash := 'b'.repeat(64)
	executable := 'c'.repeat(64)
	mut tools := map[string]devcore.Pin{}
	for name in ['cargo', 'rustc', 'gcc', 'ld'] {
		tools[name] = devcore.Pin{'/opt/reference/bin/' + name, tool_hash}
	}
	mut executed := []Command{}
	for i, argv in commands('cargo', project) {
		executed << Command{argv: argv, executable_sha256: if i < 3 { tool_hash } else { executable },
			log: project + '/command-' + i.str() + '.log'}
	}
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: ['cargo'],
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'cargo', status: 'passed', commands: executed}]}
	mut outputs := {
		'qualification/cargo/Cargo.lock': 'd'.repeat(64)
		'qualification/cargo/target/debug/vinix-project': executable
		'qualification/cargo/project.data': 'e'.repeat(64)
	}
	verify_report(json2.encode(report), 'aarch64', ['cargo'], qualifier, tools, work, outputs)!
	mut changed := executed.clone()
	changed[2] = Command{...executed[2], argv: [tools['cargo'].path, 'test', '--offline']}
	forged := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(forged), 'aarch64', ['cargo'], qualifier, tools, work, outputs) {
		assert false, 'an unlocked test with no linker configuration passed'
	}
	mut missing_tool := tools.clone()
	missing_tool.delete('ld')
	if _ := verify_report(json2.encode(report), 'aarch64', ['cargo'], qualifier, missing_tool, work, outputs) {
		assert false, 'the linker must be pinned even though Cargo starts it indirectly'
	}
	outputs.delete('qualification/cargo/Cargo.lock')
	if _ := verify_report(json2.encode(report), 'aarch64', ['cargo'], qualifier, tools, work, outputs) {
		assert false, 'no lock file was retained'
	}
}
