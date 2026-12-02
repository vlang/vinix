// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os
import tools.development.devcore

const usage = 'Usage: installed-host BASE_INSTALLER_ISO BASE_SHA256 NESTED_FIXTURE_ISO NESTED_SHA256 NATIVE_MANAGER MANAGER_SHA256 QMP_CLIENT NEW_STATE'
const modules = ['initramfs.tar.gz', 'nested-install-overlay.tar.gz', 'nested-install-openssl.tar.gz']
const nested_logs = ['VM_DISK_INSTALLED', 'VM_DISK_BOOTED', 'VM_DISK_PERSISTED']

fn run(args []string, log string) ! {
	result := os.exec_opt(args)!
	os.write_file(log, result.output)!
	if result.exit_code != 0 { return error('${args[0]} returned ${result.exit_code}. See ${log}') }
}

fn executable(name string, variable string) !string {
	return os.find_abs_path_of_executable(os.getenv_opt(variable) or { name })
}

fn prepare(repo string, state string, base devcore.Pin, nested devcore.Pin, manager devcore.Pin, qmp string) ! {
	for pin in [base, nested, manager] { devcore.verify(pin)! }
	v := executable('v', 'VEXE')!
	cc := executable('aarch64-linux-musl-gcc', 'CC_AARCH64')!
	root := state + '/rootfs'
	os.mkdir(root)!
	mut extraction := ['xorriso', '-osirrox', 'on', '-indev', nested.path]
	for module in modules { extraction << ['-extract', '/boot/' + module, state + '/' + module] }
	run(extraction, state + '/nested-extract.log')!
	for index, module in modules {
		run(['bsdtar', '-xpf', state + '/' + module, '-C', root], state + '/module-${index}.log')!
	}
	for path in ['/opt/installer.iso', '/opt/qemu/qemu-system-aarch64', '/opt/vm.json',
		'/opt/packages/aarch64/APKINDEX.tar.gz', '/usr/bin/vinix-vm', '/usr/bin/qemu-img'] {
		if !os.is_file(root + path) { return error('nested fixture inputs are missing ${path}') }
	}
	staged_manager := root + '/usr/bin/vinix-vm'
	os.cp(manager.path, staged_manager)!
	os.chmod(staged_manager, 0o755)!
	devcore.verify(devcore.Pin{staged_manager, manager.sha256})!
	init_source := repo + '/tools/development/vmfixture/native-install.v'
	generated := state + '/init.c'
	init := root + '/sbin/init'
	run([v, '-os', 'linux', '-arch', 'arm64', '-nocache', '-gc', 'none', '-d', 'no_backtrace',
		'-d', 'no_segfault_handler', '-d', 'installed_host', '-o', generated, init_source],
		state + '/generate-init.log')!
	runtime := os.dir(os.real_path(v)) + '/vlib/os/execute_capture_nix.c'
	if !os.is_file(runtime) { return error('could not find the V process runtime source') }
	run([cc, '-static', '-O2', '-std=gnu11', '-D_GNU_SOURCE', generated, runtime, '-o', init,
		'-lm', '-lpthread'], state + '/link-init.log')!
	os.chmod(init, 0o755)!
	archive := state + '/installed-root.tar.gz'
	os.setenv('COPYFILE_DISABLE', '1', true)
	run(['bsdtar', '--format=ustar', '--uid=0', '--gid=0', '--uname=root', '--gname=root',
		'-czf', archive, '-C', root, '.'], state + '/build-root.log')!
	fixture := state + '/fixture.iso'
	run(['xorriso', '-return_with', 'FAILURE', '32', '-indev', base.path, '-outdev', fixture,
		'-map', archive, '/boot/initramfs.tar.gz', '-boot_image', 'any', 'replay'],
		state + '/build-iso.log')!
	runner_source := repo + '/tests/iso-partition-install/main.v'
	runner := state + '/partition-runner'
	run([v, '-cc', 'cc', '-o', runner, runner_source], state + '/build-runner.log')!
	mut pins := [base, nested, manager]
	for path in [@FILE, init_source, runner_source, v, cc, runtime, qmp, init, staged_manager, archive, fixture,
		...modules.map(state + '/' + it)] {
		pins << devcore.Pin{path, devcore.file_hash(path)!}
	}
	os.write_file(state + '/inputs.json', json2.encode(pins, prettify: true) + '\n')!
	os.setenv('VINIX_PARTITION_DEVELOPMENT_TIMEOUT', '2400', true)
	println('Installing the nested QEMU fixture and booting the Vinix disk twice')
	run([runner, 'arm64', fixture, qmp, state + '/vm', '--development'], state + '/run.log')!
}

fn view_installed_partition(state string) !string {
	disk := state + '/vm/target.img'
	info := state + '/partition.txt'
	run(['sgdisk', '-i', '8', disk], info)!
	geometry := os.read_file(info)!.split_into_lines().filter(it.starts_with('First sector: '))
	if geometry.len != 1 { return error('cannot read the installed system partition offset') }
	sector := geometry[0].all_after('First sector: ').all_before(' ').u64()
	if sector == 0 || sector % 2048 != 0 { return error('expected a MiB-aligned system partition') }
	partition := state + '/system.raw'
	run(['dd', 'if=' + disk, 'of=' + partition, 'bs=1048576', 'skip=${sector / 2048}',
		'conv=sparse'], state + '/partition-copy.log')!
	// debugfs reads the VJFS inode layout in a scratch copy with the ext2 signature.
	mut file := os.open_file(partition, 'r+')!
	defer { file.close() }
	magic_offset := u64(1024 + 56)
	if file.read_bytes_at(2, magic_offset) != [u8(0x56), 0x4a] {
		return error('missing VJFS signature on the installed system partition')
	}
	file.seek(i64(magic_offset), .start)!
	file.write([u8(0x53), 0xef])!
	return partition
}

fn export(state string) ! {
	paths := state + '/evidence'
	for character in ['"', '\\', '\n', '\r'] {
		if paths.contains(character) { return error('unsupported path for debugfs: ${paths}') }
	}
	os.mkdir(paths)!
	partition := view_installed_partition(state)!
	defer { os.rm(partition) or {} }
	debugfs := executable('debugfs', 'VINIX_DEBUGFS')!
	mut digests := map[string]string{}
	files := [...nested_logs.map(it + '.log'), 'disk.qcow2']
	for name in files {
		from := '/home/developer/vm/' + name
		target := paths + '/' + name
		run([debugfs, '-R', 'dump "${from}" "${target}"', partition], target + '.readback.log')!
		digests[name] = devcore.file_hash(target)!
	}
	for index, marker in nested_logs {
		log := os.read_file(paths + '/' + marker + '.log')!
		if !log.split_into_lines().any(it.trim_space() == 'VINIX_NATIVE_' + marker) {
			return error('missing persisted serial marker ${marker}')
		}
		if index != 0 && !log.contains('/dev/vda2 / ext4 rw') {
			return error('inner guest did not report its installed root in ${marker}')
		}
	}
	for boot in ['disk-build', 'disk-verify'] {
		log := os.read_file(state + '/vm/' + boot + '.log')!
		if !log.contains('NATIVE VM INSTALLED HOST: UID/GID 1000, device ')
			|| !log.contains('NATIVE VM POLICY: unapproved JIT exec refused for UID/GID 1000') {
			return error('missing ordinary account or JIT policy evidence in ${boot}')
		}
	}
	image_tool := executable('qemu-img', 'VINIX_QEMU_IMG')!
	run([image_tool, 'check', '-f', 'qcow2', paths + '/disk.qcow2'], paths + '/qcow2-check.log')!
	os.write_file(paths + '/sha256.json', json2.encode(digests, prettify: true) + '\n')!
}

fn qualify(args []string) ! {
	if args.len != 8 { return error(usage) }
	state := os.abs_path(args[7])
	devcore.fresh_directory(state)!
	repo := os.dir(os.dir(os.dir(os.dir(@FILE))))
	prepare(repo, state, devcore.Pin{os.real_path(args[0]), args[1]},
		devcore.Pin{os.real_path(args[2]), args[3]}, devcore.Pin{os.real_path(args[4]), args[5]},
		os.real_path(args[6]))!
	export(state)!
	println('Installed Vinix hosted Alpine as UID/GID 1000. The managed disk survived a cold boot of both guests.')
}

fn main() {
	qualify(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
