// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import json2
import os
import tarstream

const source_inputs = ['scripts/build-userland-aarch64.sh', 'build-support/alpine-resolve',
	'build-support/alpine-resolve.v', 'build-support/alpine-provenance.v', 'build-support/alpinecore',
	'build-support/apkprovenance', 'build-support/cachecli', 'build-support/cachekey',
	'build-support/devtoolsarchive', 'build-support/find-v.sh', 'build-support/pack-devtools.v',
	'build-support/run-v-tool.sh', 'build-support/sourcecommand', 'build-support/tarcore',
	'build-support/tarstream', 'tools/sourcecommand', 'tools/packages/imageinputs']
const receipt_name = './usr/share/vinix/provenance/alpine-toolchain.json'
const required_executables = ['./usr/bin/aarch64-alpine-linux-musl-gcc', './usr/bin/vim',
	'./usr/bin/btop']

struct AlpinePackage {
	archive        string
	archive_sha256 string
}

struct ReceiptPackage {
	info AlpinePackage
}

struct Receipt {
	architecture string
	packages     []ReceiptPackage
}

fn digest(path string) !string {
	mut file := os.open(path)!
	defer { file.close() }
	mut hash := sha256.new()
	mut buffer := []u8{len: 64 * 1024}
	for {
		count := file.read(mut buffer) or {
			if err is os.Eof { break }
			return err
		}
		if count == 0 { break }
		hash.write(buffer[..count])!
	}
	return hash.sum([]u8{}).hex()
}

fn command(argv []string, env map[string]string, cwd string, log string, success bool) !string {
	mut proc := os.new_process(os.find_abs_path_of_executable(argv[0])!)
	defer { proc.close() }
	proc.set_args(argv[1..])
	proc.set_environment(env)
	proc.set_work_folder(cwd)
	proc.set_redirect_stdio_merged()
	proc.run()
	output := proc.stdout_slurp()
	proc.wait()
	os.write_file(log, argv.map(os.quoted_path(it)).join(' ') + '\n' + output)!
	if (proc.code == 0) != success {
		return error('${argv[0]} exited ${proc.code}. See ${log}')
	}
	return output.trim_space()
}

fn seed_cache(cache string, output string) !map[string]string {
	os.mkdir(output)!
	mut pins := map[string]string{}
	for name in os.ls(cache)! {
		if !name.ends_with('.apk') && name !in ['main_APKINDEX', 'community_APKINDEX'] { continue }
		path := '${cache}/${name}'
		if (os.lstat(path)!).get_filetype() != .regular {
			return error('not a regular cache input ${path}')
		}
		os.cp(path, '${output}/${name}')!
		pins[name] = digest('${output}/${name}')!
	}
	if pins.len < 3 || 'main_APKINDEX' !in pins || 'community_APKINDEX' !in pins {
		return error('expected both Alpine indexes and their cached APKs')
	}
	mut names := pins.keys()
	names.sort()
	lines := names.map('${pins[it]}  ${it}')
	os.write_file(os.dir(output) + '/alpine-inputs.sha256', lines.join_lines() + '\n')!
	return pins
}

fn populate(side string, evidence string, pins map[string]string, mtime i64, env map[string]string) ! {
	os.mkdir(side)!
	os.mkdir(side + '/repo')!
	command(['tar', '-xf', evidence + '/source.tar'], env, side + '/repo',
		evidence + '/' + os.file_name(side) + '-extract.log', true)!
	os.mkdir_all(side + '/out/downloads')!
	for name, pin in pins {
		path := side + '/out/downloads/' + name
		os.cp(evidence + '/alpine-inputs/' + name, path)!
		os.utime(path, mtime, mtime)!
		if digest(path)! != pin { return error('copied Alpine input differs: ${name}') }
	}
	os.utime(side + '/repo/scripts/build-userland-aarch64.sh', mtime, mtime)!
	os.mkdir(side + '/tmp')!
}

fn build(side string, evidence string, pins map[string]string, env map[string]string, mask string) !string {
	mut options := env.clone()
	options['TMPDIR'] = side + '/tmp'
	options['VTMP'] = side + '/tmp'
	options['VCACHE'] = side + '/tmp/cache'
	options['VTOOLS_CACHE_DIR'] = side + '/tmp/tool-cache'
	options['VINIX_AARCH64_USERLAND_BUILD_DIR'] = side + '/out'
	argv := ['bash', '-c', 'umask "$1"; exec "$2" --devtools-only', 'devtools-rebuild', mask,
		side + '/repo/scripts/build-userland-aarch64.sh']
	command(argv, options, side + '/repo', evidence + '/' + os.file_name(side) + '-build.log', true)!
	mut present := os.ls(side + '/out/downloads')!
	present.sort()
	mut expected := pins.keys()
	expected.sort()
	if present != expected { return error('the supposedly offline cache changed names') }
	for name in present {
		if digest(side + '/out/downloads/' + name)! != pins[name] {
			return error('the APK cache changed during the production stage: ${name}')
		}
	}
	selection := evidence + '/' + os.file_name(side) + '-selection.tsv'
	os.cp(side + '/out/packages', selection)!
	archive := evidence + '/' + os.file_name(side) + '.tar'
	os.rename(side + '/out/alpine-devtools.tar', archive)!
	return archive
}

fn verify_archive(archive string, epoch i64, pins map[string]string, evidence string) ! {
	mut reader := tarstream.open_plain(archive)!
	defer { reader.close() }
	mut count := 0
	mut found := []string{}
	mut data := ''
	for {
		member := reader.next() or {
			if err is tarstream.End { break }
			return err
		}
		count++
		if member.uid != 0 || member.gid != 0 || member.uname != 'root' || member.gname != 'root'
			|| member.mtime != epoch {
			return error('uncontrolled archive metadata at ${member.name}')
		}
		if member.name in required_executables {
			mut bytes := []u8{len: 20}
			if !member.regular() || member.mode & 0o111 == 0 || reader.read(mut bytes)! != bytes.len
				|| bytes[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1] || bytes[18..20] != [
				u8(183),
				0,
			] {
				return error('missing AArch64 executable at ${member.name}')
			}
			found << member.name
		} else if member.name == receipt_name {
			if !member.regular() || member.size <= 0 || member.size > 2 * 1024 * 1024 {
				return error('invalid devtools provenance member')
			}
			mut bytes := []u8{len: int(member.size)}
			reader.read(mut bytes)!
			data = bytes.bytestr()
		}
	}
	found.sort()
	mut required := required_executables.clone()
	required.sort()
	if found != required { return error('the devtools CLI payload is incomplete') }
	receipt := json2.decode[Receipt](data)!
	if receipt.architecture != 'aarch64' || receipt.packages.len == 0 {
		return error('the devtools provenance names the wrong architecture or empty closure')
	}
	for package in receipt.packages {
		if pins[package.info.archive] != package.info.archive_sha256 || package.info.archive !in pins {
			return error('the provenance does not match pinned APK ${package.info.archive}')
		}
	}
	os.write_file(evidence + '/toolchain.json', data)!
	os.write_file(evidence + '/result.txt', 'members=${count}\npackages=${receipt.packages.len}\n' +
		'bytes=${os.file_size(archive)}\nsha256=${digest(archive)!}\n')!
}

fn verify(state string, repo string, revision string, cache string) ! {
	os.mkdir(state)!
	evidence := state + '/devtools-reproducibility'
	os.mkdir(evidence, mode: 0o700)!
	offline := state + '/offline'
	os.mkdir(offline)!
	os.symlink(os.find_abs_path_of_executable('false')!, offline + '/curl')!
	mut env := os.environ()
	for name in ['ALPINE_MIRROR', 'ALPINE_BRANCH', 'ALPINE_VERSION', 'VINIX_ALPINE_BASE_ONLY',
		'VFLAGS', 'TAR_OPTIONS', 'COPYFILE_DISABLE'] {
		env.delete(name)
	}
	env['PATH'] = offline + ':' + os.getenv('PATH')
	env['LC_ALL'] = 'C'
	env['VINIX_ALPINE_DEVTOOLS'] = '1'
	v := os.real_path(os.find_abs_path_of_executable(os.getenv_opt('V') or { 'v' })!)
	env['V'] = v
	commit := command(['git', 'rev-parse', '--verify', '${revision}^{commit}'], env, repo,
		evidence + '/revision.log', true)!
	epoch := command(['git', 'show', '-s', '--format=%ct', commit], env, repo, evidence + '/epoch.log', true)!
	env['SOURCE_DATE_EPOCH'] = epoch
	mut argv := ['git', 'archive', '--output=${evidence}/source.tar', commit]
	argv << source_inputs
	command(argv, env, repo, evidence + '/source.log', true)!
	mut tool_pins := []string{}
	for tool in [v, 'tar', 'bash', 'cmp'] {
		path := os.find_abs_path_of_executable(tool)!
		tool_pins << '${digest(path)!}  ${path}'
	}
	os.write_file(evidence + '/tools.sha256', tool_pins.join_lines() + '\n')!
	command([v, 'version'], env, repo, evidence + '/v-version.log', true)!
	command(['tar', '--version'], env, repo, evidence + '/tar-version.log', true)!
	os.write_file(evidence + '/source.txt', '${commit}\n${epoch}\n${digest(evidence + '/source.tar')!}\n')!
	pins := seed_cache(cache, evidence + '/alpine-inputs')!
	first := state + '/first'
	second := state + '/independent-second'
	populate(first, evidence, pins, epoch.i64() + 37, env)!
	populate(second, evidence, pins, epoch.i64() + 3721, env)!
	env['TZ'] = 'UTC0'
	first_out := build(first, evidence, pins, env, '022')!
	env['TZ'] = 'JST-9'
	second_out := build(second, evidence, pins, env, '077')!
	command(['cmp', first_out, second_out], env, state, evidence + '/compare.log', true)!
	verify_archive(first_out, epoch.i64(), pins, evidence)!

	// A rejected epoch must leave an earlier published name untouched.
	prior := first + '/out/alpine-devtools.tar'
	os.write_file(prior, 'previous archive\n')!
	env['VINIX_AARCH64_USERLAND_BUILD_DIR'] = first + '/out'
	env['TMPDIR'] = first + '/tmp'
	env['VTMP'] = first + '/tmp'
	// This is a valid compiler timestamp beyond the ISO and USTAR policy range.
	env['SOURCE_DATE_EPOCH'] = '4354819200'
	refused := command([first + '/repo/scripts/build-userland-aarch64.sh', '--devtools-only'], env,
		first + '/repo', evidence + '/invalid-epoch.log', false)!
	if !refused.contains('pack-devtools: SOURCE_DATE_EPOCH must be non-negative Unix seconds through 2107')
		|| os.read_file(prior)! != 'previous archive\n' {
		return error('the writer did not refuse the date while preserving the published archive')
	}
	print(os.read_file(evidence + '/result.txt')!)
}

fn main() {
	if os.args.len != 5 {
		eprintln('usage: devtools-reproducibility NEW_STATE VINIX_CHECKOUT REVISION ALPINE_DOWNLOADS')
		exit(2)
	}
	verify(os.abs_path(os.args[1]), os.abs_path(os.args[2]), os.args[3],
		os.abs_path(os.args[4])) or {
		eprintln('devtools-reproducibility: ${err}')
		exit(1)
	}
}
