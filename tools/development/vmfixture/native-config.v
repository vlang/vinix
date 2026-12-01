// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os

fn main() {
	if os.args.len != 2 {
		eprintln('Usage: native-config STAGED-ROOTFS')
		exit(1)
	}
	root := os.args[1]
	mut config := map[string]json2.Any{}
	config['architecture'] = 'aarch64'
	config['accelerator'] = 'tcg'
	config['jit'] = true
	config['memory_mib'] = 768
	config['cpus'] = 1
	config['disk_size_mib'] = 2048
	config['serial_console'] = true
	if os.exists(root + '/opt/packages') {
		assert os.is_file(root + '/opt/packages/aarch64/APKINDEX.tar.gz'), 'missing signed package index'
		config['shared_directory'] = '/opt/packages'
	}
	for key, path in {
		'qemu':          '/opt/qemu/qemu-system-aarch64'
		'qemu_img':      '/usr/bin/qemu-img'
		'installer_iso': '/opt/installer.iso'
		'firmware_code': '/usr/share/qemu/edk2-aarch64-code.fd'
		'firmware_vars': '/usr/share/qemu/edk2-arm-vars.fd'
	} {
		hash := os.exec(['shasum', '-a', '256', root + path])
		assert hash.exit_code == 0, hash.output
		config[key] = map[string]json2.Any{
			'path':   path
			'sha256': hash.output.fields()[0]
		}
	}
	os.write_file(root + '/opt/vm.json', json2.encode(config))!
}
