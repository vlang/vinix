// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import devtoolsarchive
import os
import time

const executables = ['vinix-desktop', 'vinix-session', 'vinix-timesync', 'vinix-service-runner',
	'vinix-diagnostics']
const diagnostics_boot = 'usr/libexec/vinix-diagnostics-boot'

struct CommandResult {
	status int
	output string
}

fn invoke(argv []string, env map[string]string, cwd string, log string) !CommandResult {
	mut child := os.new_process(os.find_abs_path_of_executable(argv[0])!)
	defer { child.close() }
	child.set_args(argv[1..])
	child.set_environment(env)
	child.set_work_folder(cwd)
	child.set_redirect_stdio_merged()
	child.run()
	output := child.stdout_slurp()
	child.wait()
	os.write_file(log, argv.map(os.quoted_path(it)).join(' ') + '\n' + output)!
	return CommandResult{child.code, output.trim_space()}
}

fn run(argv []string, env map[string]string, cwd string, log string) !string {
	result := invoke(argv, env, cwd, log)!
	if result.status != 0 {
		return error('${argv[0]} exited ${result.status}. See ${log}')
	}
	return result.output
}

fn file_hash(path string) !string {
	mut file := os.open(path)!
	defer { file.close() }
	mut digest := sha256.new()
	mut buffer := []u8{len: 64 * 1024}
	for {
		length := file.read(mut buffer) or {
			if err is os.Eof { break }
			return err
		}
		if length == 0 { break }
		digest.write(buffer[..length])!
	}
	return digest.sum([]u8{}).hex()
}

fn check_input(path string, hash string) ! {
	if file_hash(path)! != hash {
		return error('input SHA-256 mismatch for ${path}')
	}
}

fn record_environment(path string, env map[string]string, mask string) ! {
	mut keys := env.keys()
	keys.sort()
	mut lines := ['umask=${mask}', 'started_unix_ms=${time.now().unix_milli()}']
	for key in keys {
		lines << '${key}=${env[key]}'
	}
	os.write_file(path, lines.join('\n') + '\n')!
}

struct BuildInputs {
	work  string
	proof string
	arch  string
	epoch string
	llvm  string
	lld   string
}

fn (inputs BuildInputs) fresh_build(index int, common map[string]string) !string {
	attempt := '${inputs.work}/run-${index}'
	evidence := '${inputs.proof}/run-${index}'
	source := attempt + '/vinix-src'
	ui2 := attempt + '/ui2-src'
	sysroot := attempt + '/sysroot'
	toolchain := inputs.work + '/v-toolchain'
	staging := evidence + '/overlay'
	for path in [source, ui2, sysroot, toolchain, attempt + '/tmp', attempt + '/home',
		attempt + '/vmodules', staging] {
		os.mkdir_all(path)!
	}
	for archive, destination in {
		'vinix.tar':     source
		'ui2.tar':       ui2
		'sysroot.tar':   sysroot
		'v-runtime.tar': toolchain
	} {
		run(['tar', '-xf', inputs.proof + '/inputs/' + archive, '-C', destination], common,
			attempt, evidence + '/' + archive + '.log')!
	}
	run([toolchain + '/v', 'version'], common, attempt, evidence + '/v.version')!
	mtime := i64(946684800 + index * 86400)
	os.utime(source + '/desktop/platform.c.v', mtime, mtime)!
	os.utime(ui2 + '/ui/vml_compiled.v', mtime, mtime)!
	os.utime(sysroot + '/usr/lib/libc.a', mtime, mtime)!
	build := if inputs.arch == 'amd64' { attempt + '/native-output' } else { source + '/build' }
	mask := if index == 1 { '022' } else { '077' }
	env := {
		'PATH':                          inputs.llvm + ':' + inputs.lld + ':' + common['PATH']
		'HOME':                          attempt + '/home'
		'LC_ALL':                        'C'
		'TZ':                            if index == 1 { 'UTC' } else { 'Pacific/Auckland' }
		'TMPDIR':                        attempt + '/tmp'
		'VTMP':                          attempt + '/tmp'
		'VMODULES':                      attempt + '/vmodules'
		'VCACHE':                        attempt + '/v-cache'
		'V3CACHE':                       attempt + '/v3-cache'
		'VTOOLS_CACHE_DIR':              attempt + '/tool-cache'
		'VFLAGS':                        '-nocache'
		'V':                             toolchain + '/v'
		'LLVM_BIN':                      inputs.llvm
		'VINIX_AMD64_CLANG':             inputs.llvm + '/clang'
		'VINIX_AMD64_STRIP':             inputs.llvm + '/llvm-strip'
		'VINIX_AMD64_DESKTOP_BUILD_DIR': build
		'VINIX_AMD64_SYSROOT':           sysroot
		'VINIX_AARCH64_SYSROOT':         sysroot
		'VINIX_AARCH64_APP_CACHE':       attempt + '/app-cache'
		'VINIX_OPTIMIZED_MUSL':          '0'
		'VINIX_UI2_SOURCE':              ui2
		'SOURCE_DATE_EPOCH':             inputs.epoch
	}
	record_environment(evidence + '/environment.txt', env, mask)!
	os.write_file(evidence + '/source-and-sysroot-mtime.txt', '${mtime}\n')!
	command := ['bash', '-c', 'umask "$1"; shift; exec "$@"', 'desktop-build', mask, 'bash',
		'scripts/build-desktop-${inputs.arch}.sh', '--no-initramfs']
	if index == 1 {
		mut invalid := env.clone()
		invalid['SOURCE_DATE_EPOCH'] = '-1'
		rejected := invoke(command, invalid, source, evidence + '/invalid-epoch.log')!
		if rejected.status != 2 || !rejected.output.contains('SOURCE_DATE_EPOCH must be non-negative')
			|| os.exists(build) {
			return error('an invalid epoch was not rejected before staging')
		}
	}
	build_log := run(command, env, source, evidence + '/build.log')!
	if !build_log.contains('Translating') || build_log.contains('Reusing cached AArch64 desktop executable') {
		return error('the compositor did not compile from a cold tree')
	}
	for executable in executables[1..] {
		if !build_log.contains('Building ${executable} (') {
			return error('the first build of ${executable} was not observed')
		}
	}
	run(['sh', 'build-support/run-v-tool.sh', 'desktop/tools/build-services.v', '--install-only',
		'--output=' + build + '/services', '--staging=' + staging], env, source,
		evidence + '/install-services.log')!
	run(['install', '-m755', build + '/vinix-desktop', staging + '/usr/bin/vinix-desktop'], env,
		source, evidence + '/install-desktop.log')!
	if !os.is_link(staging + '/' + diagnostics_boot)
		|| os.readlink(staging + '/' + diagnostics_boot)! != '../bin/vinix-diagnostics' {
		return error('incorrect diagnostic boot link')
	}
	for directory in ['', '/usr', '/usr/bin', '/usr/libexec'] {
		os.chmod(staging + directory, 0o755)!
	}
	devtoolsarchive.pack(staging, evidence + '/overlay.tar', devtoolsarchive.parse_epoch(inputs.epoch)!)!
	os.rmdir_all(toolchain)!
	return staging
}

fn verify_elf(path string, arch string, llvm string, env map[string]string, cwd string, log string) ! {
	mut file := os.open(path)!
	defer { file.close() }
	mut header := []u8{len: 64}
	machine := if arch == 'aarch64' { u8(183) } else { u8(62) }
	if file.read(mut header)! != header.len || header[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| header[16..20] != [u8(2), 0, machine, 0] {
		return error('expected a native ${arch} ELF executable: ${path}')
	}
	if os.lstat(path)!.mode & 0o7777 != 0o755 {
		return error('incorrect executable mode: ${path}')
	}
	segments := run([llvm + '/llvm-readelf', '-lW', path], env, cwd, log)!
	for line in segments.split_into_lines() {
		segment := line.trim_space()
		if segment.starts_with('INTERP ') || segment.starts_with('DYNAMIC ') {
			return error('native overlay executable is not static: ${path}')
		}
	}
}

fn qualify(args []string) ! {
	if args.len != 12 || args[5] !in ['amd64', 'aarch64'] {
		return error('usage: MAIN NEW_STATE VINIX_REPO VINIX_REV UI2_REPO UI2_REV amd64|aarch64 SYSROOT_TAR SYSROOT_SHA256 V_RUNTIME_TAR V_RUNTIME_SHA256 LLVM_BIN LLD_BIN')
	}
	work := os.abs_path(args[0])
	repo := os.real_path(args[1])
	ui2 := os.real_path(args[3])
	sysroot_tar := os.real_path(args[6])
	v_tar := os.real_path(args[8])
	llvm := os.real_path(args[10])
	lld := os.real_path(args[11])
	if work == repo || work.starts_with(repo + '/') || os.exists(work) || os.is_link(work) {
		return error('state must be a new path outside the source repository')
	}
	check_input(sysroot_tar, args[7])!
	check_input(v_tar, args[9])!
	proof := work + '/proof'
	inputs := proof + '/inputs'
	os.mkdir_all(inputs)!
	common := {
		'PATH':   os.getenv('PATH')
		'HOME':   os.home_dir()
		'LC_ALL': 'C'
		'TZ':     'UTC'
	}
	for input, output in {
		sysroot_tar: 'sysroot.tar'
		v_tar:       'v-runtime.tar'
	} {
		os.cp(input, inputs + '/' + output)!
	}
	check_input(inputs + '/sysroot.tar', args[7])!
	check_input(inputs + '/v-runtime.tar', args[9])!
	revision := run(['git', '-C', repo, 'rev-parse', '--verify', args[2] + '^{commit}'], common, work,
		inputs + '/vinix-revision.log')!
	ui2_revision := run(['git', '-C', ui2, 'rev-parse', '--verify', args[4] + '^{commit}'], common, work,
		inputs + '/ui2-revision.log')!
	epoch := run(['git', '-C', repo, 'show', '-s', '--format=%ct', revision], common, work,
		inputs + '/epoch.log')!
	run(['git', '-C', repo, 'archive', '-o', inputs + '/vinix.tar', revision], common, work,
		inputs + '/vinix-archive.log')!
	run(['git', '-C', ui2, 'archive', '-o', inputs + '/ui2.tar', ui2_revision], common, work,
		inputs + '/ui2-archive.log')!
	mut hashes := []string{}
	for archive in ['vinix.tar', 'ui2.tar', 'sysroot.tar', 'v-runtime.tar'] {
		hashes << '${file_hash(inputs + '/' + archive)!}  ${archive}'
	}
	os.write_file(inputs + '/SHA256SUMS', hashes.join('\n') + '\n')!
	for name, executable in {
		'clang':   llvm + '/clang'
		'strip':   llvm + '/llvm-strip'
		'readelf': llvm + '/llvm-readelf'
		'ld.lld':  lld + '/ld.lld'
		'cc':      os.find_abs_path_of_executable('cc')!
	} {
		run([executable, '--version'], common, work, inputs + '/' + name + '.version')!
		os.write_file(inputs + '/' + name + '.sha256', file_hash(executable)! + '\n')!
	}
	run(['uname', '-srvm'], common, work, inputs + '/host.log')!
	run(['tar', '--version'], common, work, inputs + '/tar.version')!
	config := BuildInputs{work, proof, args[5], epoch, llvm, lld}
	first := config.fresh_build(1, common)!
	second := config.fresh_build(2, common)!
	mut matches := []string{}
	for name in executables {
		relative := 'usr/bin/' + name
		first_path := first + '/' + relative
		second_path := second + '/' + relative
		for index, path in [first_path, second_path] {
			verify_elf(path, config.arch, llvm, common, work,
				proof + '/run-${index + 1}/' + name + '.elf.log')!
		}
		run(['cmp', first_path, second_path], common, work, proof + '/' + name + '.cmp.log')!
		matches << '${file_hash(first_path)!}  ${os.file_size(first_path)}  ${relative}'
	}
	matches << '${diagnostics_boot} -> ../bin/vinix-diagnostics'
	first_tar := proof + '/run-1/overlay.tar'
	second_tar := proof + '/run-2/overlay.tar'
	run(['cmp', first_tar, second_tar], common, work, proof + '/overlay.cmp.log')!
	matches << '${file_hash(first_tar)!}  ${os.file_size(first_tar)}  overlay.tar'
	os.write_file(proof + '/matches.txt', matches.join('\n') + '\n')!
	println(matches.join('\n'))
}

fn main() {
	qualify(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
