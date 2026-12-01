// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

const alpine_main = 'https://dl-cdn.alpinelinux.org/alpine/v3.22/main/aarch64'

fn checked(argv []string) !string {
	result := os.exec(argv)
	if result.exit_code != 0 { return error('${argv[0]}: ${result.output}') }
	return result.output
}

fn download(name string, directory string) ! {
	checked(['curl', '-fsSL', '--retry', '2', '--max-time', '180', '-o', directory + '/' + name,
		alpine_main + '/' + name])!
}

fn stage(root string) ! {
	os.mkdir(root)!
	packages := root + '/aarch64'
	os.mkdir(packages)!
	index := 'APKINDEX.tar.gz'
	download(index, packages)!
	unpacked := root + '/APKINDEX'
	os.write_file(unpacked, checked(['tar', '-xOf', packages + '/' + index, 'APKINDEX'])!)!
	defer { os.rm(unpacked) or {} }
	resolver := os.join_path(os.dir(@FILE), '../../../build-support/alpine-resolve')
	// The installer carries ssl_client and openssl from the live package world.
	manifest := checked([resolver, '--index', 'main', unpacked, 'alpine-base', 'linux-virt', 'grub-efi',
		'dosfstools', 'e2fsprogs', 'sfdisk', 'linux-firmware-none', 'busybox-extras', 'ssl_client',
		'openssl'])!
	mut names := [index]
	for line in manifest.split_into_lines() {
		name := line.all_after('\t')
		if !name.ends_with('.apk') || os.base(name) != name {
			return error('invalid Alpine package in resolver output: ${line}')
		}
		download(name, packages)!
		names << name
	}
	mut hashes := []string{}
	for name in names {
		hash := checked(['shasum', '-a', '256', packages + '/' + name])!.fields()[0]
		hashes << '${hash}  aarch64/${name}'
	}
	os.write_file(root + '/SHA256SUMS', hashes.join('\n') + '\n')!
}

fn main() {
	if os.args.len != 2 {
		eprintln('Usage: native-repository FRESH-DIRECTORY')
		exit(2)
	}
	stage(os.abs_path(os.args[1])) or {
		eprintln(err)
		exit(1)
	}
}
