// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import os

const vox_dir = 'usr/libexec/vinix-vox'

fn main() {
	stage() or {
		eprintln(err.msg())
		exit(1)
	}
}

fn stage() ! {
	if os.args.len != 4 || os.args[1] !in ['aarch64', 'x86_64']
		|| os.args[3] !in ['required', 'optional'] {
		return error('usage: stage.v aarch64|x86_64 ROOT required|optional')
	}
	arch := os.args[1]
	root := os.args[2]
	required := os.args[3] == 'required'
	arch_env := if arch == 'aarch64' { 'ARM64' } else { 'AMD64' }
	default_state := if arch == 'aarch64' { 'vinix-vox' } else { 'vinix-vox-amd64' }
	state := os.home_dir() + '/.local/state/' + default_state
	override := os.getenv('VINIX_VOX_${arch_env}_STAGING')
	package := os.real_path(if override == '' { state + '/preinstall' } else { override })
	receipt := package + '/' + vox_dir + '/source-revision'
	if !os.is_file(receipt) {
		if required || override != '' {
			return error('Vox ${arch} package missing at ${package}. Build it using tests/vox/README.md.')
		}
		return
	}
	revision := os.read_file(receipt)!.trim_space()
	if revision.len != 40 || revision.bytes().any(!it.is_hex_digit() || (it >= `A` && it <= `F`)) {
		return error('invalid Vox source revision in ${receipt}')
	}
	launcher := package + '/usr/bin/vox'
	private := package + '/' + vox_dir + '/root'
	browser := private + '/usr/bin/vox'
	for elf in [launcher, browser, private + '/lib/ld-musl-${arch}.so.1'] {
		check_elf(elf, arch)!
	}
	digest := os.read_file(package + '/' + vox_dir + '/browser-sha256')!.trim_space()
	if sha256.sum(os.read_bytes(browser)!).hex() != digest {
		return error('Vox browser checksum mismatch in ${package}')
	}
	for entry in ['etc/fonts/vox.conf', 'etc/fonts/fonts.conf', 'etc/ssl/certs/ca-certificates.crt',
		'usr/share/fonts/vinix/Roboto-Regular.ttf', 'usr/lib'] {
		if !os.exists(private + '/' + entry) {
			return error('missing Vox runtime entry ${entry} in ${package}')
		}
	}
	os.mkdir_all(root + '/usr/libexec')!
	destination := root + '/' + vox_dir
	if os.exists(destination) {
		os.rmdir_all(destination)!
	}
	result := os.exec(['cp', '-Rp', package + '/' + vox_dir, destination])
	if result.exit_code != 0 {
		return error(result.output)
	}
	os.mkdir_all(root + '/usr/bin')!
	os.cp(launcher, root + '/usr/bin/vox')!
	os.chmod(root + '/usr/bin/vox', 0o755)!
	println('==> Preinstalled Vox ${revision} (${arch})')
}

fn check_elf(path string, arch string) ! {
	mut file := os.open(path)!
	defer { file.close() }
	header := file.read_bytes(20)
	machine := if arch == 'aarch64' { u8(183) } else { u8(62) }
	if header.len != 20 || header[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| header[18] != machine || header[19] != 0 || os.stat(path)!.mode & 0o111 == 0 {
		return error('expected an executable ${arch} ELF at ${path}')
	}
}
