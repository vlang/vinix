// SPDX-License-Identifier: GPL-2.0-or-later
module main

import devcore
import json2
import os
import sourcecommand
import tests.development.referencecore

struct Receipt {
	schema           int = 1
	architecture     string
	readelf          devcore.Pin
	standard_library devcore.Pin
	tools            map[string]devcore.Pin
	linker_inputs    map[string]devcore.Pin
mut:
	libraries  map[string]devcore.Pin
	sdk_sha256 string
	complete   bool
}

fn contained_file(root string, path string) !devcore.Pin {
	resolved := os.real_path(path)
	st := os.lstat(resolved)!
	if !resolved.starts_with(root + '/') || st.get_filetype() != .regular || st.mode & 0o6000 != 0 {
		return error('expected a contained regular input without set-ID bits: ' + path)
	}
	return devcore.Pin{resolved, devcore.file_hash(resolved)!}
}

fn copy_file(pin devcore.Pin, destination string) ! {
	os.cp(pin.path, destination)!
	os.chmod(destination, int(os.stat(pin.path)!.mode & 0o777))!
	devcore.verify(devcore.Pin{destination, pin.sha256})!
}

fn copy_standard_library(source string, destination string, root string) ! {
	if source.ends_with('.py') || source.ends_with('.pyc') || source.ends_with('.pyo') { return }
	st := os.lstat(source)!
	match st.get_filetype() {
		.directory {
			os.mkdir(destination, mode: 0o700)!
			for name in os.ls(source)! {
				copy_standard_library(source + '/' + name, destination + '/' + name, root)!
			}
			os.chmod(destination, int(st.mode & 0o777))!
		}
		.regular { copy_file(contained_file(root, source)!, destination)! }
		else { return error('unexpected Rust standard-library file type: ' + source) }
	}
}

fn inspect_elf(readelf string, flag string, path string) !string {
	result := sourcecommand.capture([readelf, flag, path], devcore.environment(0), 30, 65536,
		unsafe { nil })!
	if result.status != 0 {
		return error('ELF inspection failed for ' + path + ': ' + result.stderr)
	}
	return result.stdout
}

fn runtime_library(overlay string, name string) !devcore.Pin {
	for directory in ['/lib/', '/usr/lib/'] {
		path := overlay + directory + name
		if os.is_file(path) { return contained_file(overlay, path) }
	}
	return error('missing Rust runtime library: ' + name)
}

fn linker_inputs(overlay string, triple string) !map[string]devcore.Pin {
	compiler := '/usr/libexec/gcc/' + triple
	versions := os.ls(overlay + compiler)!.filter(os.is_dir(overlay + compiler + '/' + it))
	if versions.len != 1 {
		return error('the overlay must contain one native GCC toolchain version')
	}
	version := triple + '/' + versions[0]
	mut paths := map[string]devcore.Pin{}
	for name in ['collect2', 'liblto_plugin.so', 'lto-wrapper'] {
		path := 'libexec/gcc/' + version + '/' + name
		paths[path] = contained_file(overlay, overlay + '/usr/' + path)!
	}
	for name in ['crtbegin.o', 'crtbeginS.o', 'crtbeginT.o', 'crtend.o', 'crtendS.o', 'libgcc.a',
		'libgcc_eh.a'] {
		path := 'lib/gcc/' + version + '/' + name
		paths[path] = contained_file(overlay, overlay + '/usr/' + path)!
	}
	for name in ['crt1.o', 'Scrt1.o', 'rcrt1.o', 'crti.o', 'crtn.o', 'libc.a', 'libdl.a', 'libm.a',
		'libpthread.a', 'libresolv.a', 'librt.a', 'libutil.a'] {
		path := '/usr/lib/' + name
		paths['share/linker' + path] = contained_file(overlay, overlay + path)!
	}
	return paths
}

fn stage() ! {
	args := os.args[1..]
	if args == ['--help'] {
		println('Usage: v run stage-rust.v aarch64|x86_64 PREPARED-ALPINE-OVERLAY FRESH-STAGING')
		return
	}
	if args.len != 3 || args[0] !in ['aarch64', 'x86_64'] {
		return error('invalid arguments; use --help')
	}
	arch := args[0]
	overlay := os.real_path(args[1])
	requested := os.abs_path(args[2])
	out := os.real_path(os.dir(requested)) + '/' + os.base(requested)
	if os.is_link(args[1]) || !os.is_dir(overlay) || overlay == '/' || out == overlay || out.starts_with(overlay + '/') {
		return error('staging must be outside an ordinary prepared Alpine overlay')
	}
	readelf := os.find_abs_path_of_executable(arch + '-linux-musl-readelf')!
	readelf_pin := devcore.Pin{readelf, devcore.file_hash(readelf)!}
	loader := 'ld-musl-' + arch + '.so.1'
	libc_alias := 'libc.musl-' + arch + '.so.1'
	libc := runtime_library(overlay, loader)!
	referencecore.elf(libc.path, arch)!
	mut tools := map[string]devcore.Pin{}
	for name in ['rustc', 'cargo', 'gcc', 'ld'] {
		pin := contained_file(overlay, overlay + '/usr/bin/' + name)!
		referencecore.elf(pin.path, arch)!
		if !os.is_executable(pin.path)
			|| !inspect_elf(readelf, '-l', pin.path)!.contains('Requesting program interpreter: /lib/' + loader + ']') {
			return error('SDK tool must be an executable using the matching musl loader: ' + name)
		}
		tools[name] = pin
	}
	triple := arch + '-alpine-linux-musl'
	standard_library := overlay + '/usr/lib/rustlib/' + triple
	if os.is_link(standard_library) || !os.is_dir(standard_library + '/lib')
		|| !os.real_path(standard_library).starts_with(overlay + '/') {
		return error('Rust overlay needs standard libraries for ' + triple)
	}
	std := devcore.Pin{standard_library, devcore.tree_hash(standard_library)!}
	inputs := linker_inputs(overlay, triple)!
	devcore.fresh_directory(out)!
	mut receipt := Receipt{
		architecture:     arch
		readelf:          readelf_pin
		standard_library: std
		tools:            tools
		linker_inputs:    inputs
		libraries:        {
			'libc.so': libc
		}
	}
	manifest := out + '/reference-sdk.json'
	os.write_file(manifest, json2.encode(receipt, prettify: true) + '\n')!
	root := out + '/sdk'
	rust := root + '/share/rust'
	for path in [root, root + '/bin', root + '/lib', root + '/share', rust, rust + '/bin',
		rust + '/lib', rust + '/lib/rustlib'] {
		os.mkdir(path, mode: 0o755)!
	}
	copy_standard_library(std.path, rust + '/lib/rustlib/' + triple, std.path)!
	copy_file(libc, root + '/lib/libc.so')!
	for name in [libc_alias, loader] { os.symlink('libc.so', root + '/lib/' + name)! }
	for name in ['rustc', 'cargo'] {
		copy_file(tools[name], rust + '/bin/' + name)!
		os.symlink('../share/rust/bin/' + name, root + '/bin/' + name)!
	}
	for name in ['gcc', 'ld'] { copy_file(tools[name], root + '/bin/' + name)! }
	mut pending := tools.values().map(it.path)
	for path, pin in inputs {
		destination := root + '/' + path
		os.mkdir_all(os.dir(destination))!
		copy_file(pin, destination)!
		if path.starts_with('libexec/') {
			referencecore.elf(pin.path, arch)!
			pending << pin.path
		}
	}
	for pending.len > 0 {
		path := pending.pop()
		for line in inspect_elf(readelf, '-d', path)!.split_into_lines().filter(it.contains('(NEEDED)')) {
			name := line.all_after('[').all_before(']')
			if name == '' || name in ['.', '..'] || name.contains('/') || name.contains('\x00') {
				return error('invalid Rust runtime library name')
			}
			if name in receipt.libraries || name in [loader, libc_alias] { continue }
			pin := runtime_library(overlay, name)!
			referencecore.elf(pin.path, arch)!
			// Keep the large compiler libraries beside rustc's relative RUNPATH.
			// The guest runner copies the small shared library set into /lib.
			directory := if name.starts_with('librustc_driver-') || name.starts_with('libLLVM') {
				rust + '/lib/'
			} else {
				root + '/lib/'
			}
			copy_file(pin, directory + name)!
			receipt.libraries[name] = pin
			pending << pin.path
		}
	}
	referencecore.options(root, 'rust,cargo', arch)!
	for _, pin in tools { devcore.verify(pin)! }
	for _, pin in inputs { devcore.verify(pin)! }
	for _, pin in receipt.libraries { devcore.verify(pin)! }
	devcore.verify(std)!
	devcore.verify(readelf_pin)!
	receipt.sdk_sha256 = devcore.tree_hash(root)!
	receipt.complete = true
	os.write_file(manifest, json2.encode(receipt, prettify: true) + '\n')!
	println('Prepared Rust reference SDK: ' + root)
}

fn main() {
	stage() or {
		eprintln(err)
		exit(1)
	}
}
