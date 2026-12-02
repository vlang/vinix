// SPDX-License-Identifier: GPL-2.0-or-later
// Build/install the desktop's small services without staging ui2 or artwork.
module main

import os
import crypto.sha256

const service_names = ['vinix-session', 'vinix-timesync', 'vinix-service-runner', 'vinix-diagnostics']
const service_sources = ['session', 'timesync', 'runner', 'diagnostics']

fn run(program string, args []string) ! {
	mut process := os.new_process(program)
	defer { process.close() }
	process.set_args(args)
	process.run()
	process.wait()
	if process.code != 0 { return error('${program} failed (${process.code})') }
}

fn install_services(output string, staging string) ! {
	os.mkdir_all(staging + '/usr/bin')!
	for name in service_names {
		source := output + '/' + name
		if !os.is_executable(source) { return error('missing service executable: ${source}') }
		destination := staging + '/usr/bin/' + name
		if os.is_link(destination) { os.rm(destination)! }
		os.cp(source, destination)!
		os.chmod(destination, 0o755)!
	}
	os.mkdir_all(staging + '/usr/libexec')!
	boot := staging + '/usr/libexec/vinix-diagnostics-boot'
	if os.exists(boot) || os.is_link(boot) { os.rm(boot)! }
	os.symlink('../bin/vinix-diagnostics', boot)!
}

// The editable in-guest desktop also needs every module it imports from this
// repository: its own (desktop.workflowcore, ...), the package manager's
// (tools.packages.*) and the login service's (authproto, loginchannel, ...),
// and theirs in turn. build-desktop-aarch64.sh finds them through the
// repository root and tools/accounts; vinix-desktop-build finds them in
// vmodules, so stage each one there under its import path.
const client_module_roots = ['', '/tools/accounts']

fn client_module_source(root string, relative string) !string {
	for base in client_module_roots {
		path := root + base + '/' + relative
		if os.is_dir(path) && os.ls(path)!.any(it.ends_with('.v')) { return path }
	}
	return ''
}

fn stage_client_modules(root string, staging string) ! {
	vmodules := staging + '/usr/share/vinix/desktop-dev/vmodules'
	mut pending := client_module_imports(root + '/desktop')!
	mut staged := map[string]bool{}
	for pending.len > 0 {
		name := pending.pop()
		if name in staged { continue }
		staged[name] = true
		relative := name.replace('.', '/')
		source := client_module_source(root, relative)!
		// vlib, ui2 and anything else the compiler provides.
		if source == '' { continue }
		destination := vmodules + '/' + relative
		if os.is_dir(destination) { os.rmdir_all(destination)! }
		os.mkdir_all(destination)!
		// A module is one directory; its subdirectories are other modules.
		for filename in os.ls(source)! {
			path := source + '/' + filename
			if !os.is_file(path) || filename.ends_with('_test.v') { continue }
			if !filename.ends_with('.v') && !filename.ends_with('.h') && !filename.ends_with('.c') { continue }
			os.cp(path, destination + '/' + filename)!
		}
		pending << client_module_imports(source)!
	}
}

// client_module_imports lists the modules a directory's sources import.
fn client_module_imports(directory string) ![]string {
	mut names := []string{}
	for filename in os.ls(directory)! {
		if !filename.ends_with('.v') || filename.ends_with('_test.v') { continue }
		for line in os.read_lines(directory + '/' + filename)! {
			if !line.starts_with('import ') { continue }
			fields := line[7..].trim_space().split(' ')
			if fields.len > 0 && fields[0] != '' { names << fields[0] }
		}
	}
	return names
}

// Diagnostics collects boot receipts through trialboot. Include its
// repository modules in the key so a changed verifier cannot reuse a stale
// service binary.
fn diagnostics_dependency_inputs(root string) ![]string {
	mut pending := client_module_imports(root + '/desktop/services/diagnostics')!
	mut seen := map[string]bool{}
	mut paths := []string{}
	for pending.len > 0 {
		name := pending.pop()
		source := client_module_source(root, name.replace('.', '/'))!
		if source == '' || source in seen { continue }
		seen[source] = true
		for filename in os.ls(source)! {
			path := source + '/' + filename
			if !os.is_file(path) || filename.ends_with('_test.v') { continue }
			if filename.ends_with('.v') || filename.ends_with('.h') || filename.ends_with('.c') {
				paths << path
			}
		}
		pending << client_module_imports(source)!
	}
	paths.sort()
	mut inputs := []string{cap: 2 * paths.len}
	for path in paths {
		inputs << [path, sha256.sum(os.read_bytes(path)!).hex()]
	}
	return inputs
}

fn main() {
	root := os.real_path(os.join_path(os.dir(@FILE), '../..'))
	mut arch := 'arm64'
	mut sysroot := ''
	mut output := root + '/build/services'
	mut staging := ''
	mut install_only := false
	mut modules_only := false
	for arg in os.args[1..] {
		if arg.starts_with('--arch=') {
			arch = arg['--arch='.len..]
		} else if arg.starts_with('--sysroot=') {
			sysroot = os.real_path(arg['--sysroot='.len..])
		} else if arg.starts_with('--output=') {
			output = os.abs_path(arg['--output='.len..])
		} else if arg.starts_with('--staging=') {
			staging = os.abs_path(arg['--staging='.len..])
		} else if arg == '--install-only' {
			install_only = true
		} else if arg == '--client-modules-only' {
			modules_only = true
		} else {
			eprintln('Usage: build-services.v --arch=arm64|amd64|native --sysroot=DIR --output=DIR [--staging=DIR] [--install-only]')
			exit(2)
		}
	}
	if modules_only {
		if staging == '' {
			eprintln('--client-modules-only requires --staging')
			exit(2)
		}
		stage_client_modules(root, staging)!
		return
	}
	if install_only {
		if staging == '' {
			eprintln('--install-only requires --staging')
			exit(2)
		}
		install_services(output, staging)!
		return
	}
	if arch !in ['arm64', 'amd64', 'native'] {
		eprintln('unsupported service architecture')
		exit(2)
	}
	mut compiler := os.getenv('V')
	if compiler == '' { compiler = os.getenv('VINIX_V_COMPILER') }
	if compiler == '' {
		compiler = os.find_abs_path_of_executable('v') or { os.home_dir() + '/code/v/v' }
	}
	if os.is_dir(compiler) { compiler += '/v' }
	if !compiler.contains('/') { compiler = os.find_abs_path_of_executable(compiler)! }
	os.mkdir_all(output)!
	mut c_flags := ['-D_GNU_SOURCE']
	if os.getenv('SOURCE_DATE_EPOCH') != '' {
		c_flags << '-ffile-prefix-map=${root}=/usr/src/vinix'
		c_flags << '-ffile-prefix-map=${output}=/usr/src/vinix/build/services'
	}
	if arch != 'native' && sysroot == '' {
		eprintln('cross builds require --sysroot')
		exit(2)
	}
	mut llvm := os.getenv('LLVM_BIN')
	if llvm == '' { llvm = '/opt/homebrew/opt/llvm/bin' }
	clang := if arch == 'amd64' && os.getenv('VINIX_AMD64_CLANG') != '' {
		os.getenv('VINIX_AMD64_CLANG')
	} else if os.is_executable(llvm + '/clang') {
		llvm + '/clang'
	} else {
		os.find_abs_path_of_executable('clang')!
	}
	mut gcc := ''
	if arch != 'native' {
		triple := if arch == 'arm64' { 'aarch64' } else { 'x86_64' }
		base := sysroot + '/usr/lib/gcc/' + triple + '-alpine-linux-musl'
		mut versions := os.ls(base)!
		versions.sort()
		for version in versions {
			if os.is_file(base + '/' + version + '/crtbeginT.o') { gcc = base + '/' + version }
		}
		if gcc == '' {
			eprintln('missing static GCC runtime in ${base}')
			exit(1)
		}
	}
	// Cache only service source/modules and the selected compiler/runtime inputs.
	mut inputs := [compiler, arch, sysroot, clang]
	mut runtime_sources := []string{}
	process_runtime := os.dir(compiler) + '/vlib/os/execute_capture_nix.c'
	if os.is_file(process_runtime) {
		runtime_sources << process_runtime
		for path in [process_runtime, os.dir(process_runtime) + '/execute_capture_nix.h'] {
			inputs << path
			inputs << sha256.sum(os.read_bytes(path)!).hex()
		}
	}
	for directory in ['services', 'sessiondaemon', 'sessionipc', 'serviceprocess', 'servicerunner',
		'timesync', 'sessioncore', 'sessionruntime', 'diagnosticlog', 'activityhistory', 'processexits'] {
		mut files := os.walk_ext(root + '/desktop/' + directory, '.v')
		files.sort()
		for path in files {
			if path.ends_with('_test.v') { continue }
			inputs << path
			inputs << sha256.sum(os.read_bytes(path)!).hex()
		}
	}
	inputs << sha256.sum(os.read_bytes(@FILE)!).hex()
	inputs << c_flags
	for path in [compiler, if arch == 'native' { clang } else { sysroot + '/usr/lib/libc.a' }] {
		info := os.stat(path)!
		inputs << '${info.size}:${info.mtime}'
	}
	shared_key := sha256.sum(inputs.join('\n').bytes()).hex()
	for index, name in service_names {
		key := if name == 'vinix-diagnostics' {
			dependencies := diagnostics_dependency_inputs(root)!
			sha256.sum((shared_key + '\n' + dependencies.join('\n')).bytes()).hex()
		} else {
			shared_key
		}
		binary := output + '/' + name
		if os.is_executable(binary) && (os.read_file(binary + '.key') or { '' }) == key { continue }
		println('Building ${name} (${arch})')
		mut flags := ['-gc', 'none', '-manualfree', '-enable-globals', '-prod',
			'-d', 'no_backtrace', '-d', 'no_segfault_handler', '-path', '@vlib|@vmodules|' + root]
		source := root + '/desktop/services/' + service_sources[index]
		if arch == 'native' {
			run(compiler, [...flags, '-cc', 'clang', '-o', binary + '.tmp', source])!
		} else {
			generated := binary + '.c'
			run(compiler, [...flags, '-os', 'linux', '-arch', arch, '-o', generated, source])!
			triple := if arch == 'arm64' { 'aarch64' } else { 'x86_64' }
			run(clang, ['--target=' + triple + '-linux-musl', '-static', '-nostdinc', '-nostdlib',
				'-isystem', gcc + '/include', '-isystem', sysroot + '/usr/include', '-isystem',
				root + '/build-support/aarch64-cc-shim', ...c_flags, '-O2', '-fno-stack-protector',
				'-w', sysroot + '/usr/lib/crt1.o', sysroot + '/usr/lib/crti.o', gcc + '/crtbeginT.o',
				generated, ...runtime_sources, '-L' + sysroot + '/usr/lib', '-L' + gcc, '-lgcc_eh', '-lc', '-lgcc',
				'-lm', '-lpthread', gcc + '/crtend.o', sysroot + '/usr/lib/crtn.o', '-fuse-ld=lld',
				'-o', binary + '.tmp'])!
		}
		os.rename(binary + '.tmp', binary)!
		os.write_file(binary + '.key', key)!
	}
	if staging != '' { install_services(output, staging)! }
}
