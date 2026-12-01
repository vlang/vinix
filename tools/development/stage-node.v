// SPDX-License-Identifier: GPL-2.0-or-later
module main

import devcore
import json2
import os
import sourcecommand
import tests.development.referencecore

const selection = 'node,typescript,npm'
const scripts = {
	'npm': 'npm/bin/npm-cli.js'
	'tsc': 'typescript/bin/tsc'
}

struct Receipt {
	schema int = 1
	architecture string
	node devcore.Pin
	readelf devcore.Pin
	packages map[string]devcore.Pin
mut:
	libraries map[string]devcore.Pin
	sdk_sha256 string
	complete bool
}

fn directory(path string) !string {
	if os.is_link(path) || !os.is_dir(path) || os.real_path(path) == '/' {
		return error('expected a prepared ordinary directory: ' + path)
	}
	return os.real_path(path)
}

fn contained(path string, root string) bool {
	return os.real_path(path).starts_with(root + '/')
}

fn file_pin(path string, root string) !devcore.Pin {
	st := os.lstat(path)!
	if st.get_filetype() != .regular || !contained(path, root) || st.mode & 0o6000 != 0 {
		return error('expected a contained regular file without set-ID bits: ' + path)
	}
	return devcore.Pin{path, devcore.file_hash(path)!}
}

fn copy_file(pin devcore.Pin, target string) ! {
	os.cp(pin.path, target)!
	os.chmod(target, int(os.stat(pin.path)!.mode & 0o777))!
	devcore.verify(devcore.Pin{target, pin.sha256})!
}

fn copy_package(source string, target string, base string) ! {
	if source.ends_with('.py') || source.ends_with('.pyc') || source.ends_with('.pyo') { return }
	st := os.lstat(source)!
	match st.get_filetype() {
		.directory {
			os.mkdir(target, mode: 0o700)!
			for name in os.ls(source)! { copy_package(source + '/' + name, target + '/' + name, base)! }
			os.chmod(target, int(st.mode & 0o777))!
		}
		.regular { copy_file(file_pin(source, base)!, target)! }
		.symbolic_link {
			link := os.readlink(source)!
			if link.starts_with('/') || !os.exists(source) || !contained(source, base) {
				return error('package alias escapes its installation: ' + source)
			}
			os.symlink(link, target)!
		}
		else { return error('unsupported package input: ' + source) }
	}
}

fn elf_inspection(readelf string, args []string, path string) !string {
	result := sourcecommand.capture([readelf, ...args, path], devcore.environment(0), 30, 65536, unsafe { nil })!
	if result.status != 0 { return error('ELF inspection failed: ' + path + ': ' + result.stderr) }
	return result.stdout
}

fn runtime_library(overlay string, name string) !devcore.Pin {
	for directory in ['/lib/', '/usr/lib/'] {
		candidate := overlay + directory + name
		if os.is_file(candidate) { return file_pin(os.real_path(candidate), overlay) }
	}
	return error('missing Node.js runtime library: ' + name)
}

fn stage() ! {
	args := os.args[1..]
	if args == ['--help'] {
		println('Usage: v run stage-node.v aarch64|x86_64 PREPARED-NODE-PREFIX MUSL-RUNTIME-OVERLAY FRESH-STAGING')
		return
	}
	if args.len != 4 || args[0] !in ['aarch64', 'x86_64'] { return error('invalid arguments; use --help') }
	arch := args[0]
	node_prefix := directory(args[1])!
	overlay := directory(args[2])!
	requested := os.abs_path(args[3])
	out := os.real_path(os.dir(requested)) + '/' + os.base(requested)
	for source in [node_prefix, overlay] {
		if out == source || out.starts_with(source + '/') { return error('staging must be outside its input closures') }
	}
	node := file_pin(node_prefix + '/bin/node', node_prefix)!
	referencecore.elf(node.path, arch)!
	readelf := os.find_abs_path_of_executable(arch + '-linux-musl-readelf')!
	readelf_pin := devcore.Pin{readelf, devcore.file_hash(readelf)!}
	loader := 'ld-musl-' + arch + '.so.1'
	if !elf_inspection(readelf, ['-l'], node.path)!.contains('Requesting program interpreter: /lib/' + loader + ']') {
		return error('Node.js must use the musl loader for ' + arch)
	}
	libc := runtime_library(overlay, loader)!
	mut packages := map[string]devcore.Pin{}
	for name in ['npm', 'typescript'] {
		path := directory(node_prefix + '/lib/node_modules/' + name)!
		if !contained(path, node_prefix) { return error('package escapes the Node.js prefix: ' + path) }
		packages[name] = devcore.Pin{path, devcore.tree_hash(path)!}
	}
	devcore.fresh_directory(out)!
	mut receipt := Receipt{architecture: arch, node: node, readelf: readelf_pin, packages: packages,
		libraries: {'libc.so': libc}}
	manifest := out + '/reference-sdk.json'
	os.write_file(manifest, json2.encode(receipt, prettify: true) + '\n')!
	root := out + '/sdk'
	for path in [root, root + '/bin', root + '/lib', root + '/share', root + '/share/node_modules'] {
		os.mkdir(path, mode: 0o755)!
	}
	copy_file(node, root + '/bin/node')!
	copy_file(libc, root + '/lib/libc.so')!
	libc_alias := 'libc.musl-' + arch + '.so.1'
	os.symlink('libc.so', root + '/lib/' + libc_alias)!
	os.symlink('libc.so', root + '/lib/' + loader)!
	for name, pin in packages { copy_package(pin.path, root + '/share/node_modules/' + name, pin.path)! }
	for name, path in scripts { os.symlink('../share/node_modules/' + path, root + '/bin/' + name)! }
	mut pending := [root + '/bin/node']
	for pending.len > 0 {
		path := pending.pop()
		for line in elf_inspection(readelf, ['-d'], path)!.split_into_lines().filter(it.contains('(NEEDED)')) {
			name := line.all_after('[').all_before(']')
			if name == '' || name in ['.', '..'] || name.contains('/') || name.contains('\x00') {
				return error('invalid Node.js runtime library name')
			}
			if name in receipt.libraries || name in [libc_alias, loader] { continue }
			pin := runtime_library(overlay, name)!
			referencecore.elf(pin.path, arch)!
			target := root + '/lib/' + name
			copy_file(pin, target)!
			receipt.libraries[name] = pin
			pending << target
		}
	}
	referencecore.options(root, selection, arch)!
	for _, pin in packages { devcore.verify(pin)! }
	for _, pin in receipt.libraries { devcore.verify(pin)! }
	devcore.verify(node)!
	devcore.verify(readelf_pin)!
	receipt.sdk_sha256 = devcore.tree_hash(root)!
	receipt.complete = true
	os.write_file(manifest, json2.encode(receipt, prettify: true) + '\n')!
	println('Prepared Node.js reference SDK: ' + root)
}

fn main() { stage() or { eprintln(err); exit(1) } }
