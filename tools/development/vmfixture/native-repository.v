// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

const alpine_release = 'https://dl-cdn.alpinelinux.org/alpine/v3.22'

fn checked(argv []string) !string {
	result := os.exec(argv)
	if result.exit_code != 0 { return error('${argv[0]}: ${result.output}') }
	return result.output
}

fn download(root string, name string, path string, repository string, architecture string) ! {
	checked(['curl', '-fsSL', '--retry', '2', '--max-time', '180', '-o', root + '/' + path,
		'${alpine_release}/${repository}/${architecture}/${name}'])!
}

fn stage(root string, architecture string, guest_tools bool) ! {
	os.mkdir(root)!
	resolver := os.join_path(os.dir(@FILE), '../../../build-support/alpine-resolve')
	mut argv := [resolver]
	mut paths := map[string]string{}
	mut files := []string{}
	for repository in if guest_tools { ['main', 'community'] } else { ['main'] } {
		path := if guest_tools { '${repository}/${architecture}' } else { architecture }
		paths[repository] = path
		os.mkdir_all(root + '/' + path)!
		index := path + '/APKINDEX.tar.gz'
		download(root, 'APKINDEX.tar.gz', index, repository, architecture)!
		files << index
		unpacked := root + '/APKINDEX-' + repository
		os.write_file(unpacked, checked(['tar', '-xOf', root + '/' + index, 'APKINDEX'])!)!
		argv << ['--index', repository, unpacked]
	}
	defer {
		for repository, _ in paths { os.rm(root + '/APKINDEX-' + repository) or {} }
	}
	argv << if guest_tools {
		// Live Alpine's OpenRC triggers also select these service packages.
		['qemu-guest-agent', 'qemu-guest-agent-openrc', 'openssh-server', 'openssh-server-common-openrc']
	} else {
		// The installer carries ssl_client and openssl from the live package world.
		['alpine-base', 'linux-virt', 'grub-efi', 'dosfstools', 'e2fsprogs', 'sfdisk',
			'linux-firmware-none', 'busybox-extras', 'ssl_client', 'openssl']
	}
	manifest := checked(argv)!
	for line in manifest.split_into_lines() {
		repository := line.all_before('\t')
		name := line.all_after('\t')
		if repository !in paths || !name.ends_with('.apk') || os.base(name) != name {
			return error('invalid Alpine package in resolver output: ${line}')
		}
		path := paths[repository] + '/' + name
		download(root, name, path, repository, architecture)!
		files << path
	}
	mut hashes := []string{}
	for path in files {
		hash := checked(['shasum', '-a', '256', root + '/' + path])!.fields()[0]
		hashes << '${hash}  ${path}'
	}
	os.write_file(root + '/SHA256SUMS', hashes.join('\n') + '\n')!
}

fn main() {
	guest_tools := os.args.len == 4 && os.args[2] == '--guest'
	architecture := if guest_tools { os.args[3] } else { 'aarch64' }
	if (os.args.len != 2 && !guest_tools) || architecture !in ['aarch64', 'x86_64'] {
		eprintln('Usage: native-repository FRESH-DIRECTORY [--guest aarch64|x86_64]')
		exit(2)
	}
	stage(os.abs_path(os.args[1]), architecture, guest_tools) or {
		eprintln(err)
		exit(1)
	}
}
