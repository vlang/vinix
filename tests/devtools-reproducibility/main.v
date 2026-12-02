// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import os
import tarstream

const source_inputs = ['build-support/alpine-resolve', 'build-support/alpine-resolve.v',
	'build-support/alpine-provenance.v', 'build-support/alpinecore', 'build-support/apkprovenance',
	'build-support/cachecli', 'build-support/cachekey', 'build-support/devtoolsarchive',
	'build-support/find-v.sh', 'build-support/pack-devtools.v', 'build-support/run-v-tool.sh',
	'build-support/sourcecommand', 'build-support/tarcore', 'build-support/tarstream',
	'tests/devtools-reproducibility/main.v', 'tools/sourcecommand', 'tools/packages/imageinputs']
const amd64_inputs = ['build-support/init-amd64/alpine-init',
	'build-support/userland-demo/hello-amd64.v', 'build-support/stage-oh-my-zsh.sh',
	'tests/zsh/smoke.sh']

struct Profile {
	architecture        string   = 'aarch64'
	elf_machine         u8       = 183
	script              string   = 'scripts/build-userland-aarch64.sh'
	build_directory_var string   = 'VINIX_AARCH64_USERLAND_BUILD_DIR'
	option              string   = '--devtools-only'
	archive             string   = 'alpine-devtools.tar'
	evidence            string   = 'devtools-reproducibility'
	executables         []string = ['./usr/bin/aarch64-alpine-linux-musl-gcc', './usr/bin/vim',
		'./usr/bin/btop']
	amd64_base          bool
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

fn seed_cache(cache string, output string, amd64_base bool) !map[string]string {
	os.mkdir(output)!
	mut pins := map[string]string{}
	downloads := if amd64_base { cache + '/downloads' } else { cache }
	mut paths := []string{}
	for name in os.ls(downloads)! {
		if name.ends_with('.apk') || name in ['main_APKINDEX', 'community_APKINDEX']
			|| (amd64_base && name.starts_with('oh-my-zsh-') && name.ends_with('.tar.gz')) {
			paths << '${downloads}/${name}'
		}
	}
	if amd64_base {
		root_archives := os.ls(cache)!.filter(it.starts_with('alpine-minirootfs-') && it.ends_with('-x86_64.tar.gz'))
		if root_archives.len != 1 || !paths.any(os.file_name(it).starts_with('oh-my-zsh-')) {
			return error('expected an AMD64 minirootfs and cached Oh My Zsh archive')
		}
		paths << '${cache}/${root_archives[0]}'
	}
	for path in paths {
		if (os.lstat(path)!).get_filetype() != .regular {
			return error('not a regular cache input ${path}')
		}
		name := os.file_name(path)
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

fn input_destination(side string, name string) string {
	return if name.starts_with('alpine-minirootfs-') {
		'${side}/out/${name}'
	} else {
		'${side}/out/downloads/${name}'
	}
}

fn populate(profile Profile, side string, evidence string, pins map[string]string, mtime i64, env map[string]string) ! {
	os.mkdir(side)!
	os.mkdir(side + '/repo')!
	command(['tar', '-xf', evidence + '/source.tar'], env, side + '/repo',
		evidence + '/' + os.file_name(side) + '-extract.log', true)!
	os.mkdir_all(side + '/out/downloads')!
	for name, pin in pins {
		path := input_destination(side, name)
		os.cp(evidence + '/alpine-inputs/' + name, path)!
		os.utime(path, mtime, mtime)!
		if digest(path)! != pin { return error('copied Alpine input differs: ${name}') }
	}
	os.utime(side + '/repo/' + profile.script, mtime, mtime)!
	os.mkdir(side + '/tmp')!
}

fn build(profile Profile, side string, evidence string, pins map[string]string, env map[string]string, mask string) !string {
	mut options := env.clone()
	options['TMPDIR'] = side + '/tmp'
	options['VTMP'] = side + '/tmp'
	options['VCACHE'] = side + '/tmp/cache'
	options['VTOOLS_CACHE_DIR'] = side + '/tmp/tool-cache'
	options[profile.build_directory_var] = side + '/out'
	argv := ['bash', '-c', 'umask "$1"; exec "$2" "$3"', 'alpine-rebuild', mask,
		side + '/repo/' + profile.script, profile.option]
	command(argv, options, side + '/repo', evidence + '/' + os.file_name(side) + '-build.log', true)!
	mut present := os.ls(side + '/out/downloads')!
	present.sort()
	mut expected := pins.keys().filter(!it.starts_with('alpine-minirootfs-'))
	expected.sort()
	if present != expected { return error('the supposedly offline cache changed names') }
	for name, pin in pins {
		if digest(input_destination(side, name))! != pin {
			return error('an Alpine input changed during the production stage: ${name}')
		}
	}
	selection := evidence + '/' + os.file_name(side) + '-selection.tsv'
	os.cp(side + '/out/packages', selection)!
	archive := evidence + '/' + os.file_name(side) + '.tar'
	os.rename(side + '/out/' + profile.archive, archive)!
	return archive
}

fn verify_receipt(text string, architecture string, pins map[string]string) !int {
	layer := apkprovenance.match_image(text, architecture, map[string]string{})!
	for entry in layer.packages {
		if pins[entry.package.archive] != entry.package.archive_sha256 || entry.package.archive !in pins {
			return error('the provenance does not match pinned APK ${entry.package.archive}')
		}
	}
	return layer.packages.len
}

fn verify_archive(profile Profile, archive string, epoch i64, pins map[string]string, evidence string) ! {
	mut reader := tarstream.open_plain(archive)!
	defer { reader.close() }
	mut count := 0
	mut found := []string{}
	mut receipts := map[string]string{}
	mut installed := map[string]bool{}
	mut expected_receipts := [apkprovenance.toolchain_receipt_path]
	if profile.amd64_base {
		expected_receipts << [apkprovenance.minirootfs_receipt_path,
			apkprovenance.utilities_receipt_path]
	}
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
		if member.name in profile.executables {
			mut bytes := []u8{len: 20}
			if !member.regular() || member.mode & 0o111 == 0 || reader.read(mut bytes)! != bytes.len
				|| bytes[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
				|| bytes[18..20] != [profile.elf_machine, u8(0)] {
				return error('missing ${profile.architecture} executable at ${member.name}')
			}
			found << member.name
		} else if member.name.starts_with('./') && member.name[1..] in expected_receipts {
			if !member.regular() || member.size <= 0 || member.size > apkprovenance.max_receipt_bytes {
				return error('invalid Alpine provenance member')
			}
			mut bytes := []u8{len: int(member.size)}
			if reader.read(mut bytes)! != bytes.len {
				return error('truncated Alpine provenance member')
			}
			receipts[member.name[1..]] = bytes.bytestr()
		} else if profile.amd64_base {
			match member.name {
				'./root/.oh-my-zsh/oh-my-zsh.sh' {
					installed[member.name] = member.regular() && member.size > 0
				}
				'./sbin/init' { installed[member.name] = member.regular() && member.mode == 0o755 }
				'./tmp' { installed[member.name] = member.kind == `5` && member.mode == 0o1777 }
				'./usr/bin/x86_64-alpine-linux-musl-gcc' {
					installed[member.name] = member.kind == `1` && member.linkname == './usr/bin/gcc'
				}
				else {}
			}
		}
	}
	found.sort()
	mut required := profile.executables.clone()
	required.sort()
	if found != required { return error('the Alpine CLI payload is incomplete') }
	toolchain := receipts[apkprovenance.toolchain_receipt_path]
	toolchain_packages := verify_receipt(toolchain, profile.architecture, pins)!
	os.write_file(evidence + '/toolchain.json', toolchain)!
	mut extra := ''
	if profile.amd64_base {
		if installed.len != 4 || installed.values().any(!it) {
			return error('the AMD64 Alpine base files, mode or GCC hard link differ')
		}
		utilities := receipts[apkprovenance.utilities_receipt_path]
		utilities_packages := verify_receipt(utilities, profile.architecture, pins)!
		root := receipts[apkprovenance.minirootfs_receipt_path]
		base := apkprovenance.match_minirootfs(root, profile.architecture, map[string]string{})!
		if base.archive !in pins || base.archive_sha256 != pins[base.archive] {
			return error('the provenance does not match the pinned AMD64 minirootfs')
		}
		os.write_file(evidence + '/utilities.json', utilities)!
		os.write_file(evidence + '/minirootfs.json', root)!
		extra = 'utilities_packages=${utilities_packages}\nminirootfs_packages=${base.packages.len}\n'
	}
	os.write_file(evidence + '/result.txt', 'members=${count}\npackages=${toolchain_packages}\n' + extra +
		'bytes=${os.file_size(archive)}\nsha256=${digest(archive)!}\n')!
}

fn verify(profile Profile, state string, repo string, revision string, cache string) ! {
	os.mkdir(state)!
	evidence := state + '/' + profile.evidence
	os.mkdir(evidence, mode: 0o700)!
	offline := state + '/offline'
	os.mkdir(offline)!
	os.symlink(os.find_abs_path_of_executable('false')!, offline + '/curl')!
	mut env := os.environ()
	for name in ['ALPINE_MIRROR', 'ALPINE_BRANCH', 'ALPINE_VERSION', 'ALPINE_SHA256',
		'VINIX_ALPINE_BASE_ONLY', 'VINIX_AMD64_ALPINE_ARCHIVE', 'VINIX_AMD64_INITRAMFS', 'OH_MY_ZSH_REF',
		'OH_MY_ZSH_SHA256', 'OH_MY_ZSH_URL', 'VFLAGS', 'TAR_OPTIONS', 'COPYFILE_DISABLE'] {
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
	argv << profile.script
	if profile.amd64_base { argv << amd64_inputs }
	command(argv, env, repo, evidence + '/source.log', true)!
	mut tool_pins := []string{}
	for tool in [v, 'cc', 'tar', 'bash', 'cmp'] {
		path := os.find_abs_path_of_executable(tool)!
		tool_pins << '${digest(path)!}  ${path}'
	}
	os.write_file(evidence + '/tools.sha256', tool_pins.join_lines() + '\n')!
	command([v, 'version'], env, repo, evidence + '/v-version.log', true)!
	command(['cc', '--version'], env, repo, evidence + '/cc-version.log', true)!
	command(['tar', '--version'], env, repo, evidence + '/tar-version.log', true)!
	command(['uname', '-sm'], env, repo, evidence + '/host.log', true)!
	os.write_file(evidence + '/source.txt', '${commit}\n${epoch}\n${digest(evidence + '/source.tar')!}\n')!
	pins := seed_cache(cache, evidence + '/alpine-inputs', profile.amd64_base)!
	first := state + '/first'
	second := state + '/independent-second'
	populate(profile, first, evidence, pins, epoch.i64() + 37, env)!
	populate(profile, second, evidence, pins, epoch.i64() + 3721, env)!
	env['TZ'] = 'UTC0'
	first_out := build(profile, first, evidence, pins, env, '022')!
	env['TZ'] = 'JST-9'
	second_out := build(profile, second, evidence, pins, env, '077')!
	command(['cmp', first_out, second_out], env, state, evidence + '/compare.log', true)!
	verify_archive(profile, first_out, epoch.i64(), pins, evidence)!

	// A rejected epoch must leave an earlier published name untouched.
	prior := first + '/out/' + profile.archive
	os.write_file(prior, 'previous archive\n')!
	env[profile.build_directory_var] = first + '/out'
	env['TMPDIR'] = first + '/tmp'
	env['VTMP'] = first + '/tmp'
	env['VCACHE'] = first + '/tmp/cache'
	env['VTOOLS_CACHE_DIR'] = first + '/tmp/tool-cache'
	// This is a valid compiler timestamp beyond the ISO and USTAR policy range.
	env['SOURCE_DATE_EPOCH'] = '4354819200'
	refused := command([first + '/repo/' + profile.script, profile.option], env,
		first + '/repo', evidence + '/invalid-epoch.log', false)!
	if !refused.contains('pack-devtools: SOURCE_DATE_EPOCH must be non-negative Unix seconds through 2107')
		|| os.read_file(prior)! != 'previous archive\n' {
		return error('the writer did not refuse the date while preserving the published archive')
	}
	print(os.read_file(evidence + '/result.txt')!)
}

fn main() {
	mut profile := Profile{}
	mut args := os.args[1..].clone()
	if args.len > 0 && args[0] == '--amd64-base' {
		profile = Profile{
			architecture:        'x86_64'
			elf_machine:         62
			script:              'scripts/build-userland-amd64.sh'
			build_directory_var: 'VINIX_AMD64_USERLAND_BUILD_DIR'
			option:              '--alpine-only'
			archive:             'alpine-base.tar'
			evidence:            'amd64-alpine-reproducibility'
			executables:         ['./bin/busybox', './bin/zsh', './usr/bin/btop', './usr/bin/gcc',
				'./usr/bin/vim']
			amd64_base:          true
		}
		args = args[1..].clone()
	}
	if args.len != 4 {
		eprintln('usage: devtools-reproducibility [--amd64-base] NEW_STATE VINIX_CHECKOUT REVISION ALPINE_INPUT_DIRECTORY')
		exit(2)
	}
	verify(profile, os.abs_path(args[0]), os.abs_path(args[1]), args[2], os.abs_path(args[3])) or {
		eprintln('devtools-reproducibility: ${err}')
		exit(1)
	}
}
