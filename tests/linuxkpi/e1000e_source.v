// SPDX-License-Identifier: GPL-2.0-or-later
// Copy authenticated e1000e inputs without changing the shared Linux import.
// Generated files belong under obj/, never in Git.
module main

import crypto.sha256
import hosttest
import json2
import os

const driver_path = 'drivers/net/ethernet/intel/e1000e/'
const driver_units = ['82571.c', 'ich8lan.c', '80003es2lan.c', 'mac.c',
	'manage.c', 'nvm.c', 'phy.c', 'param.c', 'ethtool.c', 'netdev.c', 'ptp.c']
const driver_headers = ['80003es2lan.h', '82571.h', 'defines.h', 'e1000.h',
	'e1000e_trace.h', 'hw.h', 'ich8lan.h', 'mac.h', 'manage.h', 'nvm.h',
	'phy.h', 'regs.h']
const manifest_name = '.vinix-e1000e.json'

fn input_set(linux string, archive string, pin map[string]json2.Any) !map[string][]u8 {
	if hosttest.file_digest(archive)! != pin['sha256']!.str() {
		return error('e1000e archive differs from kernel/linuxkpi/upstream.json')
	}
	hosttest.verify_upstream(linux, pin)!
	prefix := 'linux-' + pin['version']!.str() + '/'
	mut names := [driver_path + 'Makefile', 'drivers/net/ethernet/intel/Kconfig',
		'kernel/time/timecounter.c', 'lib/hexdump.c']
	names << driver_units.map(driver_path + it)
	names << driver_headers.map(driver_path + it)
	members := hosttest.archive_members(archive, names.map(prefix + it))!
	mut result := map[string][]u8{}
	for name in names {
		result[name] = members[prefix + name] or {
			return error('Missing unchanged driver input: ' + name)
		}
	}
	kbuild := result[driver_path + 'Makefile'].bytestr()
	if !kbuild.contains('e1000e-objs :=') || !kbuild.contains('ccflags-y += -I$(src)') {
		return error('The pinned e1000e Kbuild contract changed')
	}
	objects := kbuild.all_after('e1000e-objs :=').replace('\\\n', ' ').trim_space().all_before('\n').fields()
	if objects != driver_units.map(it.all_before_last('.') + '.o') {
		return error('The pinned e1000e object list changed')
	}
	uapi_prefix := prefix + 'include/uapi/linux/netfilter'
	uapi := hosttest.archive_ascii_members(archive, [uapi_prefix], [])!
	if uapi.len == 0 { return error('Missing original netfilter UAPI headers') }
	for member, bytes in uapi {
		if !member.starts_with(uapi_prefix) {
			return error('Unexpected e1000e compiler input')
		}
		name := member[prefix.len..]
		if name.split('/').any(it == '' || it == '.' || it == '..') {
			return error('Invalid e1000e compiler input path')
		}
		result[name] = bytes
	}
	// Kbuild forwarding headers from the exact pinned generic selections.
	kbuild_generic := os.read_file(linux + '/include/uapi/asm-generic/Kbuild')!
	for name in ['ipcbuf.h', 'msgbuf.h', 'sembuf.h', 'shmbuf.h'] {
		if os.is_file(linux + '/arch/x86/include/uapi/asm/' + name)
			|| os.is_file(linux + '/arch/x86/include/asm/' + name) {
			continue
		}
		if 'mandatory-y += ' + name !in kbuild_generic.split_into_lines() {
			return error('The pinned generic selection changed: ' + name)
		}
		result['include/asm/' + name] = ('#include <asm-generic/' + name + '>\n').bytes()
	}
	for name, bytes in hosttest.e1000e_unistd64_inputs(archive, 'linux-' + pin['version']!.str())! {
		if name in result { return error('Duplicate authenticated compiler input: ' + name) }
		result[name] = bytes
	}
	return result
}

fn verify(output string, expected map[string][]u8, pin map[string]json2.Any) ! {
	mut actual := map[string]bool{}
	for path in os.walk_ext(output, '', hidden: true) {
		name := os.path_rel(output, path)!
		if name == manifest_name { continue }
		if os.is_link(path) { return error('Symlink in e1000e compiler input: ' + name) }
		if os.is_file(path) { actual[name] = true }
	}
	if actual.len != expected.len || expected.keys().any(it !in actual) {
		return error('The private e1000e compiler input set changed; clean obj/ and prepare again')
	}
	for name, bytes in expected {
		if hosttest.file_digest(os.join_path(output, name))! != sha256.sum(bytes).hex() {
			return error('Modified e1000e compiler input: ' + name)
		}
	}
	path := os.join_path(output, manifest_name)
	if os.is_link(path) { return error('Symlinked e1000e manifest') }
	manifest := hosttest.decode_json(os.read_file(path)!)!.as_map()
	if manifest['archive_sha256']!.str() != pin['sha256']!.str()
		|| manifest['linux_version']!.str() != pin['version']!.str() {
		return error('e1000e manifest does not match the authenticated archive')
	}
	files := manifest['files']!.as_map()
	if files.len != expected.len { return error('Incomplete e1000e manifest') }
	for name, bytes in expected {
		if files[name]!.str() != sha256.sum(bytes).hex() {
			return error('Changed e1000e manifest entry: ' + name)
		}
	}
}

fn prepare(output string, expected map[string][]u8, pin map[string]json2.Any) ! {
	os.mkdir_all(output)!
	// Never silently replace a modified driver with a clean copy. An
	// interrupted first extraction can resume, while contamination fails.
	for path in os.walk_ext(output, '', hidden: true) {
		name := os.path_rel(output, path)!
		if name == manifest_name { continue }
		if os.is_link(path) || (os.is_file(path) && name !in expected) {
			return error('Unexpected input in e1000e build directory: ' + name)
		}
	}
	mut names := expected.keys()
	names.sort()
	mut hashes := map[string]json2.Any{}
	for name in names {
		bytes := expected[name]
		path := os.join_path(output, name)
		checksum := sha256.sum(bytes).hex()
		if os.exists(path) {
			if os.is_link(path) || hosttest.file_digest(path)! != checksum {
				return error('Refusing to overwrite modified e1000e input: ' + name)
			}
		} else {
			os.mkdir_all(os.dir(path))!
			os.write_file_array(path, bytes)!
		}
		hashes[name] = json2.Any(checksum)
	}
	manifest := os.join_path(output, manifest_name)
	// A dangling link reports exists=false; reject it before writing JSON.
	if os.is_link(manifest) { return error('Symlinked e1000e manifest') }
	if !os.exists(manifest) {
		hosttest.write_json(manifest, json2.Any({
			'format': json2.Any(1)
			'linux_version': pin['version']!
			'archive_sha256': pin['sha256']!
			'files': json2.Any(hashes)
		}))!
	}
	verify(output, expected, pin)!
}

fn run() ! {
	if os.args.len != 5 || os.args[1] !in ['prepare', 'verify'] {
		return error('Usage: e1000e_source.v prepare|verify LINUX_SOURCE ARCHIVE OUTPUT')
	}
	linux := hosttest.resolve_path(os.args[2])!
	archive := hosttest.resolve_path(os.args[3])!
	output := hosttest.resolve_path(os.args[4])!
	if output == linux || output.starts_with(linux + os.path_separator) {
		return error('e1000e compiler inputs must remain outside the verified Linux import')
	}
	pin := hosttest.upstream_pin()!
	expected := input_set(linux, archive, pin)!
	if os.args[1] == 'prepare' {
		prepare(output, expected, pin)!
	} else {
		verify(output, expected, pin)!
	}
	println('Verified ' + expected.len.str() + ' authenticated e1000e compiler inputs; driver source unchanged')
}

fn main() {
	run() or {
		eprintln(err.msg())
		exit(1)
	}
}
