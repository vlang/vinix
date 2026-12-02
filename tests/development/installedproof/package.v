// SPDX-License-Identifier: GPL-2.0-or-later
module installedproof

import crypto.sha256
import os

pub const package_id = 'org.vinix.native-lscpu'
pub const package_version = '1.0.0'
pub const package_cli = '/usr/bin/vinix-package'
pub const recipe = 'package.json'
pub const entrypoint = 'bin/lscpu'
pub const payload = 'payload/' + entrypoint
pub const archive = 'lscpu-package.tar'

pub fn manifest(architecture string) string {
	return 'manifests/${package_id}-${architecture}-${package_version}.json'
}

pub fn object(digest string) string {
	return 'objects/' + digest
}

pub fn package_files(architecture string, digest string) []string {
	return ['work/' + payload, 'work/repository/' + manifest(architecture),
		'work/repository/' + object(digest), 'work/' + archive, 'pack-package.log']
}

pub fn verify_archive(tool []string, file string, expected map[string]string) ! {
	listing := os.exec_opt([...tool, '-tf', file])!.output
	mut members := expected.keys()
	members << 'objects'
	if listing.split_into_lines().map(it.trim_right('/')).sorted() != members.sorted() {
		return error('unexpected installed package archive members')
	}
	for name, digest in expected {
		content := os.exec_opt([...tool, '-xOf', file, name])!.output
		if sha256.hexhash(content) != digest {
			return error('installed package archive content differs for ' + name)
		}
	}
}
