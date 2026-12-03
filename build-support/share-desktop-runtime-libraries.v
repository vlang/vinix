// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

fn share_libraries(first string, second string) !u64 {
	mut shared := u64(0)
	for name in os.ls(first)! {
		source := os.join_path(first, name)
		destination := os.join_path(second, name)
		source_info := os.lstat(source)!
		destination_info := os.lstat(destination) or { continue }
		if source_info.get_filetype() == .directory && destination_info.get_filetype() == .directory {
			shared += share_libraries(source, destination)!
			continue
		}
		if source_info.get_filetype() != .regular || destination_info.get_filetype() != .regular
			|| source_info.inode == destination_info.inode || source_info.mode != destination_info.mode
			|| source_info.uid != destination_info.uid || source_info.gid != destination_info.gid
			|| source_info.mtime != destination_info.mtime || source_info.size != destination_info.size {
			continue
		}
		comparison := os.exec(['cmp', '-s', source, destination])
		if comparison.exit_code == 1 {
			continue
		}
		if comparison.exit_code != 0 {
			return error('could not compare ${source} and ${destination}: ${comparison.output}')
		}
		temporary := '${destination}.vinix-link-${os.getpid()}'
		os.link(source, temporary)!
		os.rename(temporary, destination) or {
			os.rm(temporary) or {}
			return err
		}
		shared += source_info.size
	}
	return shared
}

fn run() ! {
	if os.args.len != 2 {
		return error('usage: share-desktop-runtime-libraries STAGING')
	}
	runtimes := os.join_path(os.abs_path(os.args[1]), 'usr', 'libexec')
	fusecode := os.join_path(runtimes, 'vinix-fusecode', 'lib')
	vendetta := os.join_path(runtimes, 'vinix-vendetta', 'usr', 'lib')
	if !os.is_dir(fusecode) || !os.is_dir(vendetta) {
		return
	}
	shared := share_libraries(fusecode, vendetta)!
	println('    Shared ${shared} bytes of identical FuseCode and Vendetta libraries')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
