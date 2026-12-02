// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import hosttest
import os

// Linux builds the first three units as r8169 and supplies the Realtek PHY
// separately. Headers next to the C sources must come from the same archive.
const realtek_mac = 'drivers/net/ethernet/realtek/'
const units = [realtek_mac + 'r8169_main.c', realtek_mac + 'r8169_firmware.c',
	realtek_mac + 'r8169_phy_config.c', 'drivers/net/phy/realtek.c']

// Kbuild normally emits these forwarders when the architecture supplies no
// override. Use the original headers to reach the compatibility API errors.
fn generate_ipc_headers(linux string, include string) ! {
	kbuild := (os.read_file(linux + '/include/uapi/asm-generic/Kbuild')!).split_into_lines()
	os.mkdir_all(include + '/asm')!
	for name in ['ipcbuf.h', 'msgbuf.h', 'sembuf.h', 'shmbuf.h'] {
		if os.is_file(linux + '/arch/x86/include/uapi/asm/' + name)
			|| os.is_file(linux + '/arch/x86/include/asm/' + name) {
			continue
		}
		if 'mandatory-y += ${name}' !in kbuild {
			return error('Pinned x86 Kbuild selection changed for ${name}')
		}
		os.write_file(include + '/asm/' + name, '#include <asm-generic/${name}>\n')!
	}
}

fn run() !int {
	pin := hosttest.upstream_pin()!
	release := 'linux-' + pin['version']!.str()
	linux := hosttest.resolve_path(hosttest.env_default('LINUXKPI_SOURCE_DIR',
		os.join_path(hosttest.upstream_default(), release)))!
	archive := os.join_path(os.dir(linux), release + '.tar.xz')
	if hosttest.file_digest(archive)! != pin['sha256']!.str() {
		return error('Linux archive differs from upstream.json')
	}
	hosttest.verify_upstream(linux, pin)!
	state := hosttest.work_dir('', 'vinix-r8169-audit-')!
	println('Retaining compiler inputs and logs in ${state}')
	hosttest.run(['git', '-C', hosttest.root(), 'rev-parse', 'HEAD'],
		os.join_path(state, 'revision.log'))!
	prefix := release + '/'
	files := [...units, realtek_mac + 'r8169.h', realtek_mac + 'r8169_firmware.h']
	members := hosttest.archive_members(archive, files.map(prefix + it))!
	for file in files {
		bytes := members[prefix + file] or { return error('Missing upstream file ${file}') }
		path := os.join_path(state, file)
		os.mkdir_all(os.dir(path))!
		os.write_file_array(path, bytes)!
	}
	include := os.join_path(state, 'include')
	kernel := os.join_path(hosttest.root(), 'kernel')
	hosttest.audit_headers_from_source(include, linux)!
	generate_ipc_headers(linux, include)!
	compiler_text := hosttest.env_default('CC', 'clang')
	compiler := hosttest.shell_split(compiler_text)!
	hosttest.run([...compiler, '--version'], os.join_path(state, 'compiler.log'))!
	flags := ['--target=x86_64-unknown-none', '-std=gnu11', '-ffreestanding', '-fwrapv', '-nostdinc',
		'-Werror=implicit-function-declaration', '-D__KERNEL__', '-DCONFIG_PCI=1', '-DCONFIG_NET=1',
		'-DCONFIG_PHYLIB=1', '-DCONFIG_MDIO_BUS=1', '-DCONFIG_FW_LOADER=1', '-DCONFIG_CRC32=1',
		'-DCONFIG_R8169=1', '-DCONFIG_REALTEK_PHY=1', '-include', 'linux/kconfig.h', '-include',
		linux + '/include/linux/compiler_types.h', '-isystem', kernel + '/freestnd-c-hdrs', '-I',
		include, '-I', kernel + '/linuxkpi/include', '-I', kernel + '/c', '-I', linux + '/include',
		'-I', linux + '/include/uapi', '-I', linux + '/arch/x86/include', '-I',
		linux + '/arch/x86/include/uapi']
	bounds := os.join_path(include, 'generated/bounds.h')
	hosttest.generate_bounds(linux, archive, bounds, bounds + '.d', bounds + '.json',
		compiler_text, flags)!
	mut compiled := 0
	for unit in units {
		name := os.file_name(unit).all_before_last('.')
		module_name := if name == 'realtek' { 'realtek' } else { 'r8169' }
		module_file := os.dir(unit) + '/' + module_name
		log := os.join_path(state, name + '.log')
		result := hosttest.capture([...compiler, ...flags, '-DKBUILD_BASENAME="${name}"',
			'-DKBUILD_MODNAME="${module_name}"', '-D__KBUILD_MODNAME=kmod_${module_name}',
			'-DKBUILD_MODFILE="${module_file}"', '-c', os.join_path(state, unit), '-o',
			os.join_path(state, name + '.o')], log, 120, os.environ())!
		if result.code == 0 {
			compiled++
			println('PASS ${unit}')
		} else {
			diagnostic := result.stderr.split_into_lines().filter(it.contains('error:'))
			println('FAIL ${unit}: ${diagnostic[0] or { 'see ${log}' }}')
		}
	}
	for file in files {
		if hosttest.file_digest(os.join_path(state, file))! != sha256.hexhash(members[prefix + file]!.bytestr()) {
			return error('Upstream driver changed during compilation: ${file}')
		}
	}
	println('Compiled ${compiled}/${units.len} unchanged ${release} Realtek units against Vinix LinuxKPI')
	return if compiled == units.len { 0 } else { 1 }
}

fn main() {
	if os.args.len != 1 {
		eprintln('Usage: audit_r8169.v (optional CC and LINUXKPI_SOURCE_DIR environment variables)')
		exit(2)
	}
	exit(run() or {
		eprintln(err.msg())
		exit(2)
	})
}
