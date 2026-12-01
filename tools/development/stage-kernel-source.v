// SPDX-License-Identifier: GPL-2.0-or-later
module main

import devcore
import json2
import os
import sourcecore

struct KernelSourceReceipt {
	schema            int    = 1
	architecture      string
	source_revision   string
	source_sha256     string
	git_dependencies  map[string]string
	nanoprintf_sha256 string
}

fn stage(repository string, state string, requested_revision string, architecture string) ! {
	root := os.real_path(repository)
	absolute := os.abs_path(state)
	output := os.real_path(os.dir(absolute)) + '/' + os.file_name(absolute)
	if output == root || output.starts_with(root + '/kernel/') {
		return error('stage outside the kernel source tree')
	}
	commit := if requested_revision == '' { sourcecore.revision(root)! } else { requested_revision }
	devcore.fresh_directory(output)!
	source := output + '/source'
	scratch := output + '/scratch'
	os.mkdir(source, mode: 0o755)!
	os.mkdir(scratch, mode: 0o700)!
	sourcecore.export_kernel(root, commit, source, scratch, architecture)!
	os.rmdir_all(scratch)!
	receipt := KernelSourceReceipt{
		architecture:      architecture
		source_revision:   commit
		source_sha256:     devcore.tree_hash(source)!
		git_dependencies:  sourcecore.kernel_git_dependencies
		nanoprintf_sha256: sourcecore.kernel_nanoprintf_sha256
	}
	os.write_file(output + '/kernel-source.json', json2.encode(receipt, prettify: true) + '\n')!
	println(source)
}

fn main() {
	original := os.args[1..]
	explicit := original.len > 0 && original[0] in ['aarch64', 'x86_64']
	architecture := if explicit { original[0] } else { 'aarch64' }
	args := original[if explicit { 1 } else { 0 }..]
	if args.len !in [2, 3] {
		eprintln('Usage: stage-kernel-source [aarch64|x86_64] VINIX-CHECKOUT NEW-STATE-DIRECTORY [FULL-COMMIT]')
		exit(2)
	}
	stage(args[0], args[1], if args.len == 3 { args[2] } else { '' }, architecture) or {
		eprintln(err)
		exit(1)
	}
}
