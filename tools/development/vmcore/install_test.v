// SPDX-License-Identifier: GPL-2.0-or-later
module vmcore

import devcore
import json2
import os
import qmpclient
import sourcecommand
import time

fn test_vm_input_copy_keeps_exact_bytes_and_removes_invalid_copy() ! {
	root := os.join_path(os.temp_dir(), 'vinix-vmi-copy-${os.getpid()}')
	devcore.fresh_directory(root)!
	defer { os.rmdir_all(root) or {} }
	source := root + '/source'
	destination := root + '/destination'
	content := 'VM input\x00\xff'.repeat(24000) + 'short final block'
	os.write_file(source, content)!
	pin := installer_pin(source)!
	mut refused := false
	copy_vm_input(devcore.Pin{pin.path, '0'.repeat(64)}, destination, 0o400) or {
		refused = true
	}
	assert refused
	assert !os.exists(destination)
	copy_vm_input(pin, destination, 0o400)!
	assert os.read_file(destination)! == content
	assert os.stat(destination)!.mode & 0o777 == 0o400
	refused = false
	copy_vm_input(pin, destination, 0o600) or { refused = true }
	assert refused
	assert os.stat(destination)!.mode & 0o777 == 0o400
	assert devcore.file_hash(destination)! == pin.sha256
}

fn installer_pin(path string) !devcore.Pin {
	return devcore.Pin{os.real_path(path), devcore.file_hash(path)!}
}

fn install_test_command(argv []string) !sourcecommand.Output {
	return sourcecommand.capture(argv, os.environ(), 120, 65536, unsafe { nil })!
}

fn installer_cli(root string) !string {
	cli := root + '/vinix-vm'
	result := install_test_command([@VEXE, '-enable-globals', '-gc', 'none', '-cc', 'cc', '-o',
		cli, os.dir(os.dir(@FILE)) + '/vm.v'])!
	assert result.status == 0, result.stderr
	return cli
}

fn check_install_media(state string, attached bool) ! {
	mut monitor := qmpclient.connect_checked(os.real_path(state) + '/qmp.sock',
		time.sys_mono_now() + u64(5 * time.second), unsafe { nil })!
	defer { monitor.close() }
	blocks := monitor.request('query-block', {})!.as_array()
	mut present := false
	for block in blocks {
		details := block.as_map()
		device := details['device'] or { json2.Any('') }
		if device.str() == 'installer' {
			inserted := details['inserted']!.as_map()
			assert inserted['ro']!.bool()
			assert inserted['file']!.str() == os.real_path(state) + '/installer.iso'
			present = true
		}
	}
	assert present == attached, blocks.str()
}

fn wait_for_install_vm(state string) ! {
	deadline := time.sys_mono_now() + u64(30 * time.second)
	for time.sys_mono_now() < deadline {
		if os.exists(state + '/qmp.sock') {
			// A listening monitor can accept external commands before the manager
			// has completed its readiness check. Wait for startup's channel lease.
			mut channels := guest_lease(state) or {
				time.sleep(50 * time.millisecond)
				continue
			}
			channels.release()
			return
		} else {
			time.sleep(50 * time.millisecond)
		}
	}
	return error(os.read_file(state + '/qemu.log') or { 'VM failed to start' })
}

fn test_install_provisions_blank_disk_and_does_not_change_normal_boot() {
	qemu := os.find_abs_path_of_executable('qemu-system-aarch64') or {
		println('SKIP: managed installation test requires qemu-system-aarch64')
		return
	}
	image_tool := os.find_abs_path_of_executable('qemu-img')!
	firmware := os.getenv_opt('VINIX_VM_TEST_FIRMWARE') or {
		if os.is_dir('/opt/homebrew/share/qemu') {
			'/opt/homebrew/share/qemu'
		} else {
			'/usr/share/qemu'
		}
	}
	temp_root := os.getenv_opt('VINIX_VM_TEST_TMPDIR') or { '/tmp' }
	root := os.join_path(temp_root, 'vinix-vmi-${os.getpid()}')
	devcore.fresh_directory(root)!
	defer { os.rmdir_all(root) or {} }
	iso := root + '/boot media.iso'
	os.write_file(iso, 'read-only test media'.repeat(2048))!
	config := Config{
		architecture:   'aarch64'
		memory_mib:     128
		disk_size_mib:  128
		installer_iso:  installer_pin(iso)!
		serial_console: true
		start_paused:   true
		qemu:           installer_pin(qemu)!
		qemu_img:       installer_pin(image_tool)!
		firmware_code:  installer_pin(firmware + '/edk2-aarch64-code.fd')!
		firmware_vars:  installer_pin(firmware + '/edk2-arm-vars.fd')!
	}
	cli := installer_cli(root)!
	state := root + '/vm'
	input := root + '/config.json'
	for size in [0, 63, 4194305, 128] {
		mut document := json2.decode[map[string]json2.Any](json2.encode(config))!
		document['disk_size_mib'] = size
		if size == 128 {
			document['disk'] = document['installer_iso']!
		}
		os.write_file(input, json2.encode(document))!
		failed := install_test_command([cli, 'init', input, state])!
		assert failed.status != 0 && failed.stderr.contains('either a raw disk pin'), failed.stderr
		assert !os.exists(state)
	}
	os.write_file(input, json2.encode(config))!
	result := install_test_command([cli, 'init', input, state])!
	assert result.status == 0, result.stderr
	stored_iso := state + '/installer.iso'
	assert devcore.file_hash(stored_iso)! == config.installer_iso.sha256
	assert os.stat(stored_iso)!.mode & 0o777 == 0o400
	info := install_test_command([image_tool, 'info', '--output=json', state + '/disk.qcow2'])!
	assert info.status == 0, info.stderr
	disk := json2.decode[map[string]json2.Any](info.stdout)!
	assert disk['format']!.str() == 'qcow2'
	assert disk['virtual-size']!.i64() == 128 * 1024 * 1024
	assert disk['actual-size']!.i64() < disk['virtual-size']!.i64()
	// Source media can be discarded after init. Install uses the pinned copy.
	os.rm(iso)!
	for action in ['start-install', 'start'] {
		if action == 'start' { os.rm(stored_iso)! }
		mut owner := os.new_process(cli)
		owner.set_args([action, state])
		owner.set_redirect_stdio()
		owner.run()
		defer {
			control('stop', state) or {}
			owner.wait()
			owner.close()
		}
		wait_for_install_vm(state)!
		check_install_media(state, action == 'start-install')!
		assert os.lstat(state + '/serial.sock')!.get_filetype() == .socket
		control('stop', state)!
		owner.wait()
		assert owner.code == 0, owner.stderr_read()
		if action == 'start-install' {
			assert devcore.file_hash(stored_iso)! == config.installer_iso.sha256
			os.chmod(stored_iso, 0o600)!
			os.write_file(stored_iso, 'different media')!
			log := os.read_file(state + '/qemu.log')!
			vars := devcore.file_hash(state + '/vars.fd')!
			refused := install_test_command([cli, 'start-install', state])!
			assert refused.status != 0 && refused.stderr.contains('input changed'), refused.stderr
			assert os.read_file(state + '/qemu.log')! == log
			assert devcore.file_hash(state + '/vars.fd')! == vars
			os.rm(stored_iso)!
			os.symlink(root + '/config.json', stored_iso)!
			symlink := install_test_command([cli, 'start-install', state])!
			assert symlink.status != 0 && symlink.stderr.contains('must be a regular file'), symlink.stderr
			assert os.is_link(stored_iso)
		}
	}
}
