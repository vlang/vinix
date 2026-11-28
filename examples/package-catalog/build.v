// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import json2
import os
import tools.packages.pkgcore

struct Artifact {
	path string
	bytes u64
	sha256 string
}

struct Build {
	format int = 1
	profile string = 'native-sdk'
	version string
	compiler string
	artifacts []Artifact
	catalog_sha256 string
}

fn command(program string, arguments []string) ! {
	mut process := os.new_process(program)
	process.set_args(arguments)
	process.wait()
	code := process.code
	process.close()
	if code != 0 { return error('${program} failed (${code})') }
}

fn compile_application(v string, cc string, repository string, output string, architecture string, example string, name string) ! {
	directory := repository + '/examples/package-' + example
	source := if example == 'wave-player' { directory } else { directory + '/main.v' }
	c_file := output + '/' + architecture + '-' + name + '.c'
	command(v, ['-nocache', '-gc', 'none', '-manualfree', '-path', '@vlib|@vmodules|' + repository,
		'-d', 'no_backtrace', '-d', 'no_segfault_handler', '-os', 'linux', '-arch',
		if architecture == 'aarch64' { 'arm64' } else { 'amd64' }, '-o', c_file, source])!
	command(cc, ['-static', '-O2', '-std=gnu11', '-D_GNU_SOURCE', c_file,
		'-o', output + '/roots/' + architecture + '/bin/' + name, '-lm', '-lpthread'])!
	os.rm(c_file)!
}

fn pack_wave_player(output string, architecture string, version string) ! {
	manifest := pkgcore.Package{
		id: 'org.vinix.wave-player'
		version: version
		architecture: architecture
		name: 'Wave Player'
		description: 'Plays 48 kHz, 16-bit stereo PCM WAV documents through the Vinix audio portal.'
		license: 'GPL-2.0-or-later'
		kind: 'native'
		entrypoint: 'bin/wave-player'
		permissions: ['audio', 'files']
		associations: ['audio/wav']
	}
	path := output + '/wave-player-' + architecture + '.json'
	os.write_file(path, json2.encode(manifest) + '\n')!
	mut packed := pkgcore.pack(path, output + '/roots/' + architecture, output + '/workspace')!
	packed.close()
}

fn build(version string, destination string, wave_player bool) ! {
	pkgcore.version_parts(version)!
	repository := os.dir(os.dir(os.dir(@FILE)))
	v := os.find_abs_path_of_executable(os.getenv_opt('V') or { 'v' })!
	mut compilers := map[string]string{}
	for architecture in ['aarch64', 'x86_64'] {
		compilers[architecture] = os.find_abs_path_of_executable(architecture + '-linux-musl-gcc')!
	}
	output := os.abs_path(destination)
	if os.exists(output) || os.is_link(output) { return error('native SDK build output must be new') }
	// Reserve a private output exclusively; remove this build's partial results
	// on failure. No signing key, repository enrollment or network is involved.
	os.mkdir(output, mode: 0o700)!
	mut completed := false
	defer { if !completed { os.rmdir_all(output) or {} } }
	for architecture in ['aarch64', 'x86_64'] {
		root := output + '/roots/' + architecture
		os.mkdir_all(root + '/bin')!
		os.mkdir_all(root + '/licenses')!
		os.cp(repository + '/tools/packages/appsdk/LICENSE', root + '/licenses/application-sdk-MIT.txt')!
		os.cp(os.dir(v) + '/LICENSE', root + '/licenses/v-MIT.txt')!
		os.cp(os.getenv_opt('VINIX_MUSL_COPYRIGHT') or { repository + '/build-support/musl/COPYRIGHT' }, root + '/licenses/musl-MIT.txt')!
		if wave_player {
			os.cp(repository + '/LICENSE', root + '/licenses/GPL-2.0.txt')!
			compile_application(v, compilers[architecture], repository, output, architecture, 'wave-player', 'wave-player')!
			pack_wave_player(output, architecture, version)!
		} else {
			for example in ['hello', 'counter', 'memo'] {
				name := if example == 'hello' { 'package-hello' } else { example }
				compile_application(v, compilers[architecture], repository, output, architecture, example, name)!
			}
		}
	}
	mut catalog_sha256 := ''
	if !wave_player {
		profile := pkgcore.native_catalog(version, output + '/roots', output + '/lock')!
		pkgcore.pack_catalog(profile.catalog, output + '/roots', output + '/workspace')!
		catalog_sha256 = profile.catalog_sha256
	}
	mut paths := os.walk_ext(output + '/roots', '')
	paths << v
	for _, compiler in compilers { paths << compiler }
	paths.sort()
	mut artifacts := []Artifact{}
	for path in paths {
		if !os.is_file(path) { continue }
		bytes := os.read_bytes(path)!
		artifacts << Artifact{ path: if path.starts_with(output + '/') { path[output.len + 1..] } else { path },
			bytes: u64(bytes.len), sha256: sha256.sum(bytes).hex() }
		unsafe { bytes.free() }
	}
	profile_name := if wave_player { 'wave-player' } else { 'native-sdk' }
	os.write_file(output + '/build.json', json2.encode(Build{ profile: profile_name, version: version,
		compiler: v, artifacts: artifacts, catalog_sha256: catalog_sha256 }) + '\n')!
	completed = true
	message := if wave_player { 'Wave Player is ready for review/signing: ' } else { 'Native SDK catalog is ready for review/signing: ' }
	println(message + output + '/workspace')
}

fn main() {
	wave_player := os.args.len == 4 && os.args[3] == '--wave-player'
	if os.args.len != 3 && !wave_player {
		eprintln('usage: v run examples/package-catalog/build.v VERSION NEW_BUILD_DIRECTORY [--wave-player]')
		exit(2)
	}
	build(os.args[1], os.args[2], wave_player) or { eprintln(err); exit(1) }
}
