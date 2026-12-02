// SPDX-License-Identifier: GPL-2.0-or-later
module main

import devcore
import hwhost
import os

struct Package {
	filename string
	member   string
	arm64    string
	amd64    string
}

const packages = [
	Package{'musl-1.2.5-r12.apk', 'lib/ld-musl-ARCH.so.1', 'f37e73d41880bbc653b771c7d8962c8739bff773503f5155c14fab1bd7c4d52f', 'abfcfe822d37bb6fa621d7d682e26eba95152c642dc5619b768b4e4a9789133e'},
	Package{'libssl3-3.3.7-r2.apk', 'usr/lib/libssl.so.3', 'd494a0a211dd78a8055c24885fc06375eabb79c82ae797f7f694cefbf3653b79', '00e674d00a80c9808580546dd388093c1c67f21628a9d70e27628bddc86a31e8'},
	Package{'libcrypto3-3.3.7-r2.apk', 'usr/lib/libcrypto.so.3', '2303cca13dc8bba5798744a68abd07530abb35ab339d9cc4640fc53276049af0', '3c6fb1c90a974ef0fc83687868712340ca3df3ef5206cfc79fd81ff16f22596a'},
	Package{'openssl-3.3.7-r2.apk', 'usr/bin/openssl', 'c51751e76d2594f32f04e00678b5678c5a285904b89b6207fb7d15574e508833', 'a444f449e2993d6b37fd5c9d9928b4378bb33a2362c0d0084ac940f564aaeb97'},
]

fn stage_inputs(arch string, downloads string, overlay string, kernel string, state string) ! {
	mut hashes := ['${devcore.file_hash(kernel)!}  ${kernel}']
	for pkg in packages {
		path := downloads + '/' + pkg.filename
		hash := if arch == 'aarch64' { pkg.arm64 } else { pkg.amd64 }
		pin := devcore.Pin{path, hash}
		devcore.verify(pin)!
		member := pkg.member.replace('ARCH', arch)
		result := os.exec(['bsdtar', '-xpf', path, '-C', overlay, member])
		if result.exit_code != 0 { return error('failed to extract ${member}: ${result.output}') }
		qualified := overlay + '/' + member
		if os.lstat(qualified)!.get_filetype() != .regular {
			return error('expected an ordinary ELF at ${qualified}')
		}
		devcore.verify(pin)!
		hashes << '${hash}  ${path}'
		hashes << '${devcore.file_hash(qualified)!}  ${qualified}'
	}
	os.symlink('ld-musl-${arch}.so.1', overlay + '/lib/libc.musl-${arch}.so.1')!
	os.write_file(state + '/inputs.sha256', hashes.join('\n') + '\n')!
}

fn run() ! {
	if os.args.len != 5 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('Usage: run.v aarch64|x86_64 KERNEL ALPINE_APK_DIRECTORY FRESH_STATE')
	}
	arch := os.args[1]
	kernel := os.real_path(os.args[2])
	downloads := os.real_path(os.args[3])
	if !os.is_file(kernel) || !os.is_dir(downloads) {
		return error('missing kernel or Alpine APK directory')
	}
	state := os.abs_path(os.args[4])
	devcore.fresh_directory(state)!
	stage := state + '/stage'
	os.mkdir(stage, mode: 0o755)!
	stage_inputs(arch, downloads, stage, kernel, state)!
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, arch, '')!
	init := hwhost.build_program(host, root + '/tests/development/tls/guest.v', state + '/program',
		'init', ['tools'])!
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name:      'native-https'
		about:     'ordinary-account HTTPS with explicit trust and a real loopback exchange'
		arches:    [arch]
		qemu:      ['-nic', 'none']
		required:  ['HWTEST START native-https', 'HTTPS UID/GID 1000: OpenSSL 3.3.7',
			'HTTPS PASS TLSv1.2', 'HTTPS PASS TLSv1.3', 'HTTPS PASS rejected trust',
			'HTTPS PASS rejected hostname', 'HTTPS PASS workspace 1 and owned process retirement',
			'HTTPS PASS workspace 2 and owned process retirement', 'HWTEST END native-https']
		forbidden: ['HTTPS FAIL', 'KERNEL PANIC', 'FATAL EXCEPTION']
		ending:    .running
	}, hwhost.Run{
		kernel:     kernel
		guest:      init
		extras:     stage
		state:      state + '/vm'
		timeout:    if arch == 'x86_64' { 300 } else { 120 }
		memory_mib: if arch == 'x86_64' { 2048 } else { 1024 }
		keep:       true
	})
	println(outcome.tail.join('\n'))
	if !outcome.passed { return error(outcome.reason) }
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
