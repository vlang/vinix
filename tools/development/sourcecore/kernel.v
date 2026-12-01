// SPDX-License-Identifier: GPL-2.0-or-later
module sourcecore

import crypto.sha256
import os

pub const kernel_git_dependencies = {
	'freestnd-c-hdrs':  'a87c192f3eb66b0806740dc67325f9ad23fc2d0b'
	'cc-runtime':       '576a01179f3298a4795b92f42c088f9f8800b56b'
	'c/flanterm':       '9d0f67b89db1d83236f9ac291339248ba3d5f479'
	'uacpi-repository': '4ab3a78006a930e2cda5a92f33fc84e1ec6b4a3d'
	'lwip-repository':  '77dcd25a72509eb83f72b033d219b1d40cd8eb95'
}

pub const kernel_nanoprintf_sha256 = 'cb4f3b6fdb061c204fc641a3fd950d89daae1097bb1585f881cff056f775f6f1'

const sampler_imports = {
	'tests/native-generators/cachecli':      '../../build-support/cachecli'
	'tests/native-generators/cachekey':      '../../build-support/cachekey'
	'tests/native-generators/hosttest':      '../linuxkpi/hosttest'
	'tests/native-generators/sourcecommand': '../../tools/sourcecommand'
}

const sampler_host_sources = [
	'tests/linuxkpi/hosttest/core.v',
	'tests/linuxkpi/hosttest/compiler.v',
	'tests/linuxkpi/hosttest/module.v',
	'tests/linuxkpi/hosttest/module_api.v',
	'tests/linuxkpi/hosttest/module_fs_abi.h',
	'tests/linuxkpi/hosttest/module_text.v',
	'tests/linuxkpi/hosttest/module_unicode.v',
]

fn kernel_file(path string) bool {
	return !os.file_name(path).starts_with('.')
}

fn kernel_and_sampler_file(path string) bool {
	return kernel_file(path) && (!path.ends_with('_test.v') || path.starts_with('kernel/'))
}

fn move_kernel_sources(source string, target string) ! {
	for name in os.ls(source)! {
		os.rename(source + '/' + name, target + '/' + name)!
	}
}

fn normalize_directories(path string) ! {
	if os.is_link(path) || !os.is_dir(path) { return }
	os.chmod(path, 0o755)!
	for name in os.ls(path)! {
		normalize_directories(path + '/' + name)!
	}
}

fn lwip_file(path string) bool {
	return path == 'COPYING' || path.starts_with('src/include/')
		|| path == 'src/netif/ethernet.c'
		|| (path.starts_with('src/core/') && path.ends_with('.c'))
}

// Build the input to the standard generic production make target.
// Dependencies come from the same immutable inputs as kernel/get-deps.
pub fn export_kernel(root string, commit string, destination string, scratch string, architecture string) ! {
	match architecture {
		'aarch64' { export(root, commit, ['kernel'], destination, kernel_file)! }
		'x86_64' {
			export(root, commit, ['kernel', 'build-support/find-v.sh', 'build-support/run-v-tool.sh',
				'tests/native-generators/main.v', 'tests/native-generators/generators',
				'build-support/cachecli', 'build-support/cachekey', 'tools/packages/imageinputs',
				'tools/sourcecommand', ...sampler_host_sources], destination, kernel_and_sampler_file)!
			for path, target in sampler_imports {
				if git(root, ['show', commit + ':' + path], 256)! != target {
					return error('kernel sampler import changed: ' + path)
				}
				os.symlink(target, destination + '/' + path)!
			}
		}
		else { return error('unsupported kernel source architecture: ' + architecture) }
	}
	kernel := destination + '/kernel'
	recipe := os.read_file(kernel + '/get-deps')!
	for name, revision in kernel_git_dependencies {
		if !recipe.contains('\n    ' + name + ' \\\n    ' + revision + '\n') {
			return error('kernel dependency recipe changed for ' + name)
		}
	}
	if !recipe.contains('\n    c/nanoprintf_orig.h \\\n    ' + kernel_nanoprintf_sha256 + '\n') {
		return error('kernel nanoprintf dependency recipe changed')
	}
	for name in ['freestnd-c-hdrs', 'cc-runtime', 'c/flanterm'] {
		target := kernel + '/' + name
		os.mkdir(target, mode: 0o755)!
		export_tree(root + '/kernel/' + name, kernel_git_dependencies[name], target, kernel_file)!
	}
	for name in ['uacpi-repository', 'lwip-repository'] {
		os.mkdir(scratch + '/' + name, mode: 0o755)!
	}
	uacpi := scratch + '/uacpi-repository'
	export(root + '/kernel/uacpi-repository', kernel_git_dependencies['uacpi-repository'],
		['include/uacpi', 'source', 'LICENSE'], uacpi, kernel_file)!
	os.mkdir(kernel + '/c/uacpi', mode: 0o755)!
	move_kernel_sources(uacpi + '/include/uacpi', kernel + '/c/uacpi')!
	move_kernel_sources(uacpi + '/source', kernel + '/c/uacpi')!
	os.rename(uacpi + '/LICENSE', kernel + '/c/uacpi/LICENSE')!

	lwip := scratch + '/lwip-repository'
	export(root + '/kernel/lwip-repository', kernel_git_dependencies['lwip-repository'],
		['src/include', 'src/core', 'src/netif/ethernet.c', 'COPYING'], lwip, lwip_file)!
	os.rename(lwip + '/src', kernel + '/c/lwip')!
	os.rename(lwip + '/COPYING', kernel + '/c/lwip/COPYING')!

	header := os.read_file(root + '/kernel/c/nanoprintf_orig.h')!
	if sha256.sum(header.bytes()).hex() != kernel_nanoprintf_sha256 {
		return error('kernel nanoprintf input does not match its pinned SHA-256')
	}
	os.write_file(kernel + '/c/nanoprintf.h',
		header.split('\n').filter(!it.contains('NPF_WRITEBACK(LONG_DOUBLE')).join('\n'))!
	os.write_file(destination + '/SOURCE_REVISION', commit + '\n')!
	for file in [kernel + '/c/nanoprintf.h', destination + '/SOURCE_REVISION'] {
		os.chmod(file, 0o644)!
	}
	normalize_directories(destination)!
}
