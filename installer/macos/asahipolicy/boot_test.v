// SPDX-License-Identifier: GPL-2.0-or-later
module asahipolicy

import json2
import os
import time

struct BootProfiles {
	os_list []BootProfile
}

struct BootProfile {
	external_boot bool
	partitions    []BootPartition
}

struct BootPartition {
	type_  string @[json: 'type']
	expand bool
	image  string
}

fn test_ssd_profile_only_seeds_the_new_system_partition() {
	work := os.join_path(os.temp_dir(), 'vinix-ssd-test-${os.getpid()}-${time.ticks()}')
	os.mkdir(work)!
	defer { os.rmdir_all(work) or {} }
	package := os.join_path(work, 'package')
	os.mkdir(package)!
	kernel := os.join_path(work, 'vinix')
	seed_path := os.join_path(package, 'ssd-seed.img')
	profile := os.join_path(work, 'installer_data.json')
	os.write_file(kernel, 'old kernel')!
	if _ := prepare_boot(work, kernel, true) {
		assert false
	}
	assert !os.exists(profile)
	prepare_boot(work, kernel, false)!
	live := json2.decode[BootProfiles](os.read_file(profile)!)!.os_list[0]
	assert live.external_boot && live.partitions.len == 1 && live.partitions[0].expand
	assert !os.exists(seed_path)

	mut elf := []u8{len: 20}
	copy(mut elf, '\x7fELF\x02\x01'.bytes())
	elf[18] = 62
	elf << ssd_seed.bytes()
	os.write_file_array(kernel, elf)!
	if _ := prepare_boot(work, kernel, true) {
		assert false
	}
	elf[18] = 183
	os.write_file_array(kernel, elf)!
	prepare_boot(work, kernel, true)!
	ssd := json2.decode[BootProfiles](os.read_file(profile)!)!.os_list[0]
	assert !ssd.external_boot && ssd.partitions.len == 2
	assert ssd.partitions[0].type_ == 'EFI' && !ssd.partitions[0].expand
	assert ssd.partitions[1].type_ == 'Linux' && ssd.partitions[1].expand
	assert ssd.partitions[1].image == 'ssd-seed.img'
	seed := os.read_bytes(seed_path)!
	assert seed.len == 4096
	assert seed[..ssd_seed.len] == ssd_seed.bytes()
	assert seed[ssd_seed.len..].all(it == 0)
}

fn test_ssd_boot_configuration_uses_exact_uuid_and_keeps_live_recovery() {
	assert is_partition_on('disk0s4', 'disk0')
	assert !is_partition_on('disk0s4s2', 'disk0')
	assert !is_partition_on('disk1s4', 'disk0')
	assert !is_partition_on('disk0', 'disk0')
	config := ssd_boot_config('12345678-ABCD-EFAB-ABCD-123456789ABC')!
	entries := config.split('\n/Run Vinix from initramfs\n')
	assert entries.len == 2
	assert entries[0].contains('vinix.disk=apple-ssd vinix.apple_ans=1 vinix.ans_rw=PARTUUID=12345678-abcd-efab-abcd-123456789abc')
	assert entries[1].contains('module_path: boot():/boot/initramfs.tar')
	assert !entries[1].contains('vinix.apple_ans')
	assert !entries[1].contains('PARTUUID=')
	for invalid in ['00000000-0000-0000-0000-000000000000', '12345678-z000-0000-0000-123456789abc',
		'12345678-abcd-efab-abcd-123456789abc\nvinix.apple_ans=0'] {
		if _ := ssd_boot_config(invalid) {
			assert false
		}
	}
}

fn test_ssd_mode_rejects_external_disk_even_when_wipe_is_available() {
	selected := Config{
		disk:       'disk4'
		allocation: minimum_allocation
		ssd:        true
	}
	if _ := selected.action('disk4', 'disk0', ['w'], []) {
		assert false
	}
}
