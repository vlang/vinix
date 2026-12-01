// SPDX-License-Identifier: GPL-2.0-or-later
module referencecore

import json2
import os
import tools.development.devcore

pub const catalog = ['make', 'cmake', 'ninja', 'sqlite', 'node', 'typescript', 'npm', 'rust', 'cargo',
	'go', 'java', 'http']

pub struct Settings {
pub:
	root string
	profiles []string
	tools map[string]devcore.Pin
}

pub fn required_tools(profiles []string) []string {
	mut names := []string{}
	for profile in profiles {
		selected := match profile {
			'make' { ['make', 'cc', 'sh'] }
			'cmake' { ['cmake', 'ninja', 'cc', 'sh'] }
			'ninja' { ['ninja', 'cc', 'sh'] }
			'sqlite' { ['sqlite3'] }
			'node' { ['node'] }
			'typescript' { ['node', 'tsc'] }
			'npm' { ['node', 'npm'] }
			'rust' { ['rustc', 'gcc', 'ld'] }
			'cargo' { ['cargo', 'rustc', 'gcc', 'ld'] }
			'go' { ['go'] }
			'java' { ['java', 'javac', 'jar'] }
			'http' { ['busybox'] }
			else { []string{} }
		}
		for name in selected { if name !in names { names << name } }
	}
	return names
}

pub fn options(root string, selection string, arch string) !Settings {
	if root == '' && selection == '' { return Settings{} }
	if root == '' || selection == '' || arch !in ['aarch64', 'x86_64'] {
		return error('reference qualification requires an SDK, explicit profiles and a supported architecture')
	}
	profiles := selection.split(',')
	if profiles.len == 0 || profiles.any(it !in catalog) {
		return error('reference profiles must select ' + catalog.join(','))
	}
	mut seen := map[string]bool{}
	for name in profiles {
		if seen[name] { return error('duplicate reference profile: ' + name) }
		seen[name] = true
	}
	if os.is_link(root) || !os.is_dir(root) { return error('reference SDK must be an ordinary directory') }
	base := os.real_path(root)
	mut tools := map[string]devcore.Pin{}
	for name in required_tools(profiles) {
		path := base + '/bin/' + name
		resolved := os.real_path(path)
		if !resolved.starts_with(base + '/') || !os.is_file(path) || !os.is_executable(path)
			|| os.stat(path)!.mode & 0o6000 != 0 {
			return error('reference tool must be executable, without set-ID bits, and inside the SDK: ' + name)
		}
		if name in ['tsc', 'npm'] { node_script(path)! }
		else { elf(path, arch)! }
		tools[name] = devcore.Pin{path, devcore.file_hash(path)!}
	}
	if os.lstat(base + '/lib/libc.so')!.get_filetype() != .regular {
		return error('reference musl runtime must be an ordinary file inside the SDK')
	}
	elf(base + '/lib/libc.so', arch)!
	return Settings{base, profiles, tools}
}

pub fn version_argv(name string) []string {
	tool := '{' + name + '}'
	return match name {
		'go' { [tool, 'version'] }
		'busybox' { [tool, '--help'] }
		'tsc', 'npm' { ['{node}', '--jitless', tool, '--version'] }
		else { [tool, '--version'] }
	}
}

fn node_script(path string) ! {
	mut file := os.open(path)!
	defer { file.close() }
	mut header := []u8{len: 64}
	count := file.read(mut header)!
	line := header[..count].bytestr().all_before('\n')
	if line !in ['#!/usr/bin/env node', '#!/usr/bin/node'] {
		return error('reference tool must be a Node.js script: ' + path)
	}
}

pub fn elf(path string, arch string) ! {
	mut file := os.open(path)!
	defer { file.close() }
	mut header := []u8{len: 20}
	count := file.read(mut header)!
	if count != 20 || header[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| (u16(header[18]) | (u16(header[19]) << 8)) != if arch == 'aarch64' { u16(183) } else { u16(62) } {
		return error('reference tool/runtime has the wrong ELF architecture: ' + path)
	}
}

pub fn artifacts(profiles []string) []string {
	mut paths := ['qualification/report.json']
	for name in profiles {
		base := 'qualification/' + name + '/'
		match name {
			'sqlite' { paths << base + 'project.db' }
			'node' { paths << [base + 'project.js', base + 'project.data'] }
			'typescript' { paths << [base + 'project.ts', base + 'project.js', base + 'project.data'] }
			'npm' { paths << [base + 'vinix-local-dependency-1.0.0.tgz', base + 'package-lock.json',
				base + 'node_modules/vinix-local-dependency/index.js', base + 'project.js', base + 'project.data'] }
			'cargo' { paths << [base + 'Cargo.lock', base + 'target/debug/vinix-project', base + 'project.data'] }
			'cmake' { paths << [base + 'build/project', base + 'project.data'] }
			'java' { paths << [base + 'Project.class', base + 'project.jar', base + 'project.data'] }
			'http' { paths << [base + 'www/cgi-bin/api', base + 'www/index.html', base + 'server.json', base + 'project.data'] }
			else { paths << [base + 'project', base + 'project.data'] }
		}
	}
	return paths
}

pub struct Command {
pub:
	argv []string
	executable_sha256 string
	exit_code int
	log string
	environment_overrides map[string]string
}

struct Verdict {
	profile string
	status string
	commands []Command
}

struct Report {
	schema int
	kernel string
	architecture string
	runner_sha256 string
	uid int
	context string
	requested []string
	command_timeout_seconds int
	jit_requested bool
	complete bool
	all_selected_passed bool
	results []Verdict
}

struct HttpProof {
	schema int
	uid int
	unauthenticated int
	wrong_password int
	get int
	head int
	missing int
	private_config int
	traversal int
	cgi int
	repeated_requests int
	group_retired bool
}

pub fn verify_http_proof(text string) ! {
	proof := json2.decode[HttpProof](text, strict: true)!
	if proof != HttpProof{1, 1000, 401, 401, 200, 200, 404, 404, 400, 200, 16, true} {
		return error('HTTP authentication, serving, CGI or retirement evidence changed')
	}
}

// Independent receipt contracts for the public reference workflows. A passing
// marker or a version command cannot substitute for the planned project.
fn commands(profile string, work string) [][]string {
	bin := '/opt/reference/bin/'
	match profile {
		'make' { return [[bin + 'make', 'CC=' + bin + 'cc'], [work + '/project']] }
		'ninja' { return [[bin + 'ninja'], [work + '/project']] }
		'cmake' { return [[bin + 'cmake', '-S', '.', '-B', 'build', '-G', 'Ninja', '-DCMAKE_C_COMPILER=' + bin + 'cc'],
			[bin + 'cmake', '--build', 'build'], [work + '/build/project']] }
		'node' { return [[bin + 'node', '--jitless', 'project.js']] }
		'typescript' { return [[bin + 'node', '--jitless', bin + 'tsc', '--strict', '--target', 'ES2020', 'project.ts'],
			[bin + 'node', '--jitless', 'project.js']] }
		'npm' { return [[bin + 'node', '--jitless', bin + 'npm', 'pack', './dependency', '--offline', '--ignore-scripts'],
			[bin + 'node', '--jitless', bin + 'npm', 'install', './vinix-local-dependency-1.0.0.tgz', '--offline', '--ignore-scripts', '--no-audit', '--no-fund'],
			[bin + 'node', '--jitless', 'project.js']] }
		'rust' { return [[bin + 'rustc', '--edition=2021', '-g', ...rust_flags(work), '-o',
			'project', 'main.rs'], [work + '/project']] }
		'cargo' {
			config := ['--config', 'build.rustc="/opt/reference/bin/rustc"', '--config',
				'build.rustflags=' + json2.encode(rust_flags(work))]
			return [[bin + 'cargo', 'generate-lockfile', '--offline'],
				[bin + 'cargo', 'build', '--offline', '--locked', '--jobs=1', ...config],
				[bin + 'cargo', 'test', '--offline', '--locked', '--jobs=1', ...config],
				[work + '/target/debug/vinix-project']]
		}
		'go' { return [[bin + 'go', 'build', '-trimpath', '-buildvcs=false', '-o', 'project', 'main.go'],
			[work + '/project']] }
		'java' { return [[bin + 'java', '--version'], [bin + 'javac', '--version'], [bin + 'jar', '--version'],
			[bin + 'javac', 'Project.java'],
			[bin + 'jar', '--create', '--date=2023-11-14T22:13:20Z', '--file', 'project.jar', '--main-class', 'Project', 'Project.class'],
			[bin + 'java', '-jar', 'project.jar']] }
		'sqlite' { return [[bin + 'sqlite3', 'project.db',
			'CREATE TABLE answer(n INTEGER); BEGIN; INSERT INTO answer VALUES(42); COMMIT; BEGIN; INSERT INTO answer VALUES(7); ROLLBACK;'],
			[bin + 'sqlite3', 'project.db', 'PRAGMA integrity_check; SELECT n FROM answer;']] }
		else { return [][]string{} }
	}
}

fn rust_flags(work string) []string {
	return ['--remap-path-prefix', work + '=.', '-C', 'linker=/opt/reference/bin/gcc',
		'-C', 'link-arg=-B/opt/reference/bin/', '-C', 'link-arg=--sysroot=/opt/reference/share/linker',
		'-C', 'target-feature=+crt-static']
}

pub fn verify_report(text string, arch string, profiles []string, qualifier_sha string,
	tool_pins map[string]devcore.Pin, work string, outputs map[string]string) ! {
	verify_report_jit(text, arch, profiles, qualifier_sha, tool_pins, work, outputs, false)!
}

pub fn verify_report_jit(text string, arch string, profiles []string, qualifier_sha string,
	tool_pins map[string]devcore.Pin, work string, outputs map[string]string, jit bool) ! {
	report := json2.decode[Report](text, strict: true)!
	if report.schema != 1 || report.kernel != 'Vinix' || report.architecture != arch
		|| report.uid != 1000 || report.context != 'vinix-native' || report.command_timeout_seconds != 600
		|| report.runner_sha256 != qualifier_sha || !report.complete || !report.all_selected_passed
		|| report.jit_requested != jit || (jit && profiles != ['java'])
		|| report.requested != profiles || report.results.len != profiles.len {
		return error('reference qualification identity or verdict failed validation')
	}
	for i, result in report.results {
		profile := profiles[i]
		if profile == 'http' {
			if result.profile != profile || result.status != 'passed' || result.commands.len != 1 { return error('HTTP server workflow is incomplete') }
			actual := result.commands[0]
			if actual.argv.len != 9 { return error('HTTP server argv changed') }
			address := actual.argv[4]
			port := address.all_after('127.0.0.1:')
			if !address.starts_with('127.0.0.1:') || port.len < 1 || port.len > 5
				|| !port.bytes().all(it >= `0` && it <= `9`) || port.int() < 1024 || port.int() > 65535 {
				return error('HTTP server must use an unprivileged loopback port')
			}
			project := work + '/qualification/http'
			pin := tool_pins['busybox'] or { return error('HTTP server executable is not pinned') }
			if actual.argv != ['/opt/reference/bin/busybox', 'httpd', '-f', '-p', address, '-h', project + '/www', '-c', project + '/server.conf']
				|| actual.executable_sha256 != pin.sha256 || actual.exit_code != -15 || actual.environment_overrides.len != 0
				|| actual.log != project + '/command-0.log' || outputs['qualification/http/www/cgi-bin/api'] != qualifier_sha {
				return error('HTTP server tool, CGI, exit or child environment failed validation')
			}
			for name in ['www/index.html', 'server.json', 'project.data'] {
				hash := outputs['qualification/http/' + name]
				if hash.len != 64 || !hash.bytes().all(it.is_hex_digit()) { return error('missing HTTP workload artifact pin') }
			}
			continue
		}
		if profile == 'java' {
			for name in ['Project.class', 'project.jar', 'project.data'] {
				hash := outputs['qualification/java/' + name]
				if hash.len != 64 || !hash.bytes().all(it.is_hex_digit()) { return error('missing Java project artifact pin: ' + name) }
			}
		}
		if profile in ['node', 'typescript', 'npm', 'rust', 'cargo'] {
			for name in artifacts([profile])[1..] {
				hash := outputs[name]
				if hash.len != 64 || !hash.bytes().all(it.is_hex_digit()) { return error('missing reference workload artifact pin: ' + name) }
			}
			for name in required_tools([profile]) {
				pin := tool_pins[name] or { return error('reference workload input is not pinned: ' + name) }
				if pin.path != '/opt/reference/bin/' + name || pin.sha256.len != 64
					|| !pin.sha256.bytes().all(it.is_hex_digit()) {
					return error('invalid reference workload input pin: ' + name)
				}
			}
		}
		project := work + '/qualification/' + profile
		expected := commands(profile, project)
		if result.profile != profile || result.status != 'passed' || result.commands.len != expected.len {
			return error('reference profile workflow is incomplete')
		}
		for index, actual in result.commands {
			argv := expected[index]
			mut hash := ''
			if argv[0].starts_with('/opt/reference/bin/') {
				pin := tool_pins[os.base(argv[0])] or { return error('reference command tool is not pinned') }
				hash = pin.sha256
			} else {
				hash = outputs[argv[0].all_after(work + '/')] or { return error('executed reference artifact is missing') }
			}
			if actual.argv != argv || actual.exit_code != 0 || actual.executable_sha256 != hash
				|| actual.environment_overrides != if jit { {'VINIX_ALLOW_WX': '1'} } else { map[string]string{} }
				|| hash.len != 64 || actual.log != project + '/command-' + index.str() + '.log' {
				return error('reference executed argv, executable pin, status or log changed')
			}
		}
	}
}
