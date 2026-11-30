// SPDX-License-Identifier: GPL-2.0-or-later
module asahipolicy

import os

const ssd_seed = 'VINIX-SSD-PROVISION-V1'

pub fn persistent_mode(mode string) !bool {
	return match mode {
		'ssd' { true }
		'initramfs' { false }
		else { error('Choose SSD or initramfs mode.') }
	}
}

// The SSD profile contains a fixed-size ESP and one expandable Linux data
// partition. Asahi writes the seed to the latter using its normal image path.
fn install_profile(ssd bool) string {
	expand_esp := !ssd
	root := if ssd {
		', {"name":"Vinix System","type":"Linux","size":"4GiB","expand":true,"image":"ssd-seed.img"}'
	} else {
		''
	}
	return '{"os_list":[{"name":"Vinix","default_os_name":"Vinix",' +
		'"boot_object":"m1n1.bin","next_object":"m1n1/boot.bin","package":"vinix.zip",' +
		'"external_boot":${expand_esp},"supported_fw":["13.5","14.8.3"],"partitions":[' +
		'{"name":"EFI","type":"EFI","size":"4GB","expand":${expand_esp},"format":"fat",' +
		'"copy_firmware":true,"copy_installer_data":true,"source":"esp"}${root}]}]}\n'
}

pub fn prepare_boot(work string, kernel string, ssd bool) ! {
	if ssd {
		binary := os.read_file(kernel)!
		if binary.len < 20 || !binary.starts_with('\x7fELF\x02\x01') || binary[18] != 183
			|| binary[19] != 0 || !binary.contains(ssd_seed) {
			return error('This Vinix image cannot boot from the SSD. Use an SSD-capable Apple M1 payload or select Run from initramfs.')
		}
		mut seed := []u8{len: 4096}
		copy(mut seed, ssd_seed.bytes())
		os.write_file_array(os.join_path(work, 'package', 'ssd-seed.img'), seed)!
	}
	os.write_file(os.join_path(work, 'installer_data.json'), install_profile(ssd))!
}

fn is_partition_on(name string, disk string) bool {
	prefix := disk + 's'
	return name.starts_with(prefix) && name.len > prefix.len
		&& name[prefix.len..].bytes().all(it >= `0` && it <= `9`)
}

fn ssd_boot_config(raw_uuid string) !string {
	uuid := raw_uuid.to_lower()
	if uuid.len != 36 || uuid == '00000000-0000-0000-0000-000000000000' {
		return error('Invalid Vinix system PARTUUID')
	}
	for i, ch in uuid.bytes() {
		if i in [8, 13, 18, 23] {
			if ch != `-` { return error('Invalid Vinix system PARTUUID') }
		} else if !(ch >= `0` && ch <= `9`) && !(ch >= `a` && ch <= `f`) {
			return error('Invalid Vinix system PARTUUID')
		}
	}
	options := '    protocol: limine\n    kernel_path: boot():/boot/vinix\n' +
		'    module_path: boot():/boot/initramfs.tar\n    kaslr: no\n'
	cmdline := '    cmdline: vinix.apple_gpu=1 vinix.apple_wifi=1'
	return 'timeout: 8\nverbose: yes\n\n/Vinix on SSD\n${options}${cmdline}' +
		' vinix.disk=apple-ssd vinix.apple_ans=1 vinix.ans_rw=PARTUUID=${uuid}\n\n' +
		'/Run Vinix from initramfs\n${options}${cmdline}\n'
}

fn write_ssd_boot_config(mountpoint string, uuid string) ! {
	if !os.is_abs_path(mountpoint) || mountpoint == '/' {
		return error('The new Vinix EFI System Partition is not mounted')
	}
	contents := ssd_boot_config(uuid)!
	path := os.join_path(mountpoint, 'boot', 'limine.conf')
	if !os.is_file(path) {
		return error('The new Vinix EFI System Partition is missing its boot files')
	}
	temporary := path + '.ssd'
	os.write_file(temporary, contents)!
	os.rename(temporary, path)!
}
