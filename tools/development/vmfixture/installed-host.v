// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os
import tools.development.devcore
import tools.development.vmfixture.guestsetup

const usage = 'Usage: installed-host BASE_INSTALLER_ISO BASE_SHA256 NESTED_FIXTURE_ISO NESTED_SHA256 NATIVE_MANAGER MANAGER_SHA256 QMP_CLIENT NEW_STATE [--guest-integration APK_REPO REPO_SHA256 SSH_ROOT SSH_ROOT_SHA256]\n       installed-host --readback STOPPED_STATE [--guest-integration]'
const x86_usage = '       installed-host --x86-media [--extended-login] BASE_INSTALLER_ISO BASE_SHA256 X86_ROOT ROOT_SHA256 NATIVE_MANAGER MANAGER_SHA256 QMP_CLIENT NEW_STATE\n       installed-host --readback STOPPED_STATE --x86-media'
const modules = ['initramfs.tar.gz', 'nested-install-overlay.tar.gz', 'nested-install-openssl.tar.gz']
const nested_logs = ['VM_DISK_INSTALLED', 'VM_DISK_BOOTED', 'VM_DISK_PERSISTED']
const x86_logs = ['VM_X86_MEDIA_BOOTED', 'VM_X86_MEDIA_PERSISTED']

fn run(args []string, log string) ! {
	result := os.exec(args)
	os.write_file(log, result.output)!
	if result.exit_code != 0 { return error('${args[0]} returned ${result.exit_code}. See ${log}') }
}

fn executable(name string, variable string) !string {
	return os.find_abs_path_of_executable(os.getenv_opt(variable) or { name })
}

fn prepare_integration(root string, state string, apk_repo devcore.Pin, ssh_root devcore.Pin) ! {
	share := root + guestsetup.installed_share
	os.mkdir(share)!
	devcore.copy_tree(apk_repo.path, share + '/repo')!
	devcore.verify(devcore.Pin{share + '/repo', apk_repo.sha256})!
	for dir in ['main', 'community'] {
		if !os.is_file(share + '/repo/${dir}/aarch64/APKINDEX.tar.gz') {
			return error('expected the signed Alpine AArch64 ${dir} package index')
		}
	}
	for path in ['/usr/bin/ssh', '/usr/lib/libcrypto.so.3'] {
		os.cp(ssh_root.path + path, root + path)!
		os.chmod(root + path, 0o755)!
	}
	// The minimal nested boot root has no user database. OpenSSH resolves the
	// effective UID through passwd before it opens a connection.
	os.write_file(root + '/etc/passwd', 'root:x:0:0:root:/root:/bin/sh\ndeveloper:x:1000:1000:Developer:/home/developer:/bin/sh\n')!
	os.write_file(root + '/etc/group', 'root:x:0:\ndeveloper:x:1000:\n')!
	os.write_file(share + '/share-proof', guestsetup.share_proof)!
	os.write_file(share + '/setup', guestsetup.script)!
	os.write_file(share + '/sshd_config', guestsetup.sshd_config)!
	client_key := root + '/opt/vm-client'
	for key in [client_key, share + '/host'] {
		run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key], state + '/key-${os.base(key)}.log')!
		os.chmod(key, 0o600)!
	}
	os.cp(client_key + '.pub', share + '/client.pub')!
	public_key := os.read_file(share + '/host.pub')!.trim_space()
	os.write_file(root + '/opt/vm-known-hosts', '[127.0.0.1]:${guestsetup.installed_port} ${public_key}\n')!
}

fn prepare(repo string, state string, base devcore.Pin, nested devcore.Pin, manager devcore.Pin, qmp string, integration []devcore.Pin, x86 bool, extended_login bool) ! {
	for pin in [base, nested, manager, ...integration] { devcore.verify(pin)! }
	v := executable('v', 'VEXE')!
	arch := if x86 { 'amd64' } else { 'arm64' }
	cc := if x86 { executable('x86_64-linux-musl-gcc', 'CC_X86_64')! }
		else { executable('aarch64-linux-musl-gcc', 'CC_AARCH64')! }
	root := state + '/rootfs'
	mut extras := []string{}
	if x86 {
		devcore.copy_tree(nested.path, root)!
		devcore.verify(devcore.Pin{root, nested.sha256})!
	} else {
		os.mkdir(root)!
		mut extraction := ['xorriso', '-osirrox', 'on', '-indev', nested.path]
		for module in modules { extraction << ['-extract', '/boot/' + module, state + '/' + module] }
		run(extraction, state + '/nested-extract.log')!
		for index, module in modules {
			path := state + '/' + module
			run(['bsdtar', '-xpf', path, '-C', root], state + '/module-${index}.log')!
			extras << path
		}
	}
	inputs := if x86 { ['/opt/qemu/qemu-system-x86_64', '/opt/code.fd', '/opt/vars.fd'] }
		else { ['/opt/qemu/qemu-system-aarch64', '/opt/packages/aarch64/APKINDEX.tar.gz', '/usr/bin/vinix-vm'] }
	for path in ['/opt/installer.iso', '/opt/vm.json', '/usr/bin/qemu-img', ...inputs] {
		if !os.is_file(root + path) { return error('nested fixture inputs are missing ${path}') }
	}
	staged_manager := root + '/usr/bin/vinix-vm'
	os.cp(manager.path, staged_manager)!
	os.chmod(staged_manager, 0o755)!
	devcore.verify(devcore.Pin{staged_manager, manager.sha256})!
	if integration.len != 0 { prepare_integration(root, state, integration[0], integration[1])! }
	init_source := repo + '/tools/development/vmfixture/native-install.v'
	generated := state + '/init.c'
	init := root + '/sbin/init'
	mut generate := [v, '-os', 'linux', '-arch', arch, '-nocache', '-gc', 'none',
		'-path', '@vlib|@vmodules|${repo}|${repo}/tests/kernel-gaps', '-d', 'no_backtrace', '-d', 'no_segfault_handler',
		'-d', 'installed_host']
	if integration.len != 0 { generate << ['-d', 'vm_guest_integration'] }
	if extended_login { generate << ['-d', 'vm_x86_extended_login'] }
	run([...generate, '-o', generated, init_source], state + '/generate-init.log')!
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
	mut pins := [base, nested, manager, ...integration]
	for path in [@FILE, init_source, runner_source, v, cc, runtime, qmp, init, staged_manager, archive, fixture,
		...extras] {
		pins << devcore.Pin{path, devcore.file_hash(path)!}
	}
	if integration.len != 0 {
		for path in [repo + '/tools/development/vmfixture/guestsetup/setup.v', root + '/usr/bin/ssh',
			root + '/usr/lib/libcrypto.so.3', root + '/opt/vm-known-hosts',
			root + guestsetup.installed_share + '/host.pub'] {
			pins << devcore.Pin{path, devcore.file_hash(path)!}
		}
	}
	os.write_file(state + '/inputs.json', json2.encode(pins, prettify: true) + '\n')!
	os.setenv('VINIX_PARTITION_DEVELOPMENT_TIMEOUT', '2400', true)
	println('Installing the nested QEMU fixture and booting the Vinix disk twice')
	run([runner, arch, fixture, qmp, state + '/vm', '--development'], state + '/run.log')!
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
	if os.exists(partition) || os.is_link(partition) { return error('scratch partition already exists') }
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

fn export(state string, integration bool, x86 bool) ! {
	paths := state + '/evidence'
	for character in ['"', '\\', '\n', '\r'] {
		if paths.contains(character) { return error('unsupported path for debugfs: ${paths}') }
	}
	os.mkdir(paths)!
	partition := view_installed_partition(state)!
	defer { os.rm(partition) or {} }
	debugfs := executable('debugfs', 'VINIX_DEBUGFS')!
	mut digests := map[string]string{}
	logs := if x86 { x86_logs } else { nested_logs }
	mut files := [...logs.map(it + '.log'), 'disk.qcow2']
	if integration {
		files << ['VM_GUEST_INTEGRATION.log', 'ssh-readback.txt', 'ssh-no-key.log', 'loopback-listener.txt']
		files << guestsetup.queries.map(it + '.json')
	}
	for name in files {
		from := '/home/developer/vm/' + name
		target := paths + '/' + name
		run([debugfs, '-R', 'dump "${from}" "${target}"', partition], target + '.readback.log')!
		digests[name] = devcore.file_hash(target)!
	}
	for index, marker in logs {
		log := os.read_file(paths + '/' + marker + '.log')!
		if !log.split_into_lines().any(it.trim_space() == 'VINIX_NATIVE_' + marker) {
			return error('missing persisted serial marker ${marker}')
		}
		if x86 && !log.split_into_lines().any(it.starts_with('/dev/sr0 ') && it.contains(' iso9660 ro')) {
			return error('inner guest did not report its read-only media in ${marker}')
		}
		if !x86 && index != 0 && !log.contains('/dev/vda2 / ext4 rw') {
			return error('inner guest did not report its installed root in ${marker}')
		}
	}
	if integration {
		mut replies := map[string]string{}
		for action in guestsetup.queries { replies[action] = os.read_file(paths + '/${action}.json')! }
		guestsetup.check(replies)!
		guest_log := os.read_file(paths + '/VM_GUEST_INTEGRATION.log')!
		if os.read_file(paths + '/ssh-readback.txt')! != guestsetup.share_proof
			|| !os.read_file(paths + '/ssh-no-key.log')!.contains('Permission denied (publickey)')
			|| !os.read_file(paths + '/loopback-listener.txt')!.contains('0100007F:08AE')
			|| !guest_log.split_into_lines().any(it.trim_space() == 'VINIX_NATIVE_VM_GUEST_INTEGRATION') {
			return error('missing persisted Alpine guest integration evidence')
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
	if x86 {
		sector := paths + '/marker-sector.bin'
		// qemu-img counts input blocks before applying the skip.
		run([image_tool, 'dd', '-f', 'qcow2', 'if=' + paths + '/disk.qcow2', 'of=' + sector,
			'bs=512', 'skip=1', 'count=2'], paths + '/qcow2-read-sector.log')!
		bytes := os.read_bytes(sector)!
		marker := 'vinix-x86-media'.bytes()
		if bytes.len != 512 || bytes[..marker.len] != marker || !bytes[marker.len..].all(it == 0) {
			return error('read back an incorrect persisted x86 disk marker')
		}
		digests['marker-sector.bin'] = devcore.file_hash(sector)!
	}
	os.write_file(paths + '/sha256.json', json2.encode(digests, prettify: true) + '\n')!
}

fn qualify(arguments []string) ! {
	mut args := arguments.clone()
	x86 := args.len > 0 && args[0] == '--x86-media'
	if x86 { args = args[1..] }
	extended_login := x86 && args.len > 0 && args[0] == '--extended-login'
	if extended_login { args = args[1..] }
	if args.len in [2, 3] && args[0] == '--readback' {
		if x86 || args.len == 3 && args[2] !in ['--guest-integration', '--x86-media'] {
			return error(usage + '\n' + x86_usage)
		}
		state := os.abs_path(args[1])
		devcore.private_directory(state)!
		export(state, args.len == 3 && args[2] == '--guest-integration', args.len == 3 && args[2] == '--x86-media')!
		println('Read back the stopped installed Vinix disk and verified persisted nested VM evidence.')
		return
	}
	if args.len != 8 && (x86 || args.len != 13 || args[8] != '--guest-integration') {
		return error(usage + '\n' + x86_usage)
	}
	integration := if args.len == 13 {
		[devcore.Pin{os.real_path(args[9]), args[10]}, devcore.Pin{os.real_path(args[11]), args[12]}]
	} else {
		[]devcore.Pin{}
	}
	state := os.abs_path(args[7])
	devcore.fresh_directory(state)!
	repo := os.dir(os.dir(os.dir(os.dir(@FILE))))
	prepare(repo, state, devcore.Pin{os.real_path(args[0]), args[1]},
		devcore.Pin{os.real_path(args[2]), args[3]}, devcore.Pin{os.real_path(args[4]), args[5]},
		os.real_path(args[6]), integration, x86, extended_login)!
	export(state, integration.len != 0, x86)!
	if x86 {
		println('Installed x86-64 Vinix hosted Alpine media as UID/GID 1000 and preserved the managed disk data across a cold boot.')
		return
	}
	println('Installed Vinix hosted Alpine as UID/GID 1000. The managed disk survived a cold boot of both guests.')
}

fn main() {
	qualify(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
