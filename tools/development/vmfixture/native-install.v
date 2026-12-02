// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import net.unix
import os
import serialcore as _
import time
import tools.development.vmfixture.guestsetup

#include <errno.h>
#include <grp.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/wait.h>

fn C.fork() int
fn C.waitpid(int, &int, int) int
fn C.setgroups(u64, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.mount(&char, &char, &char, u64, voidptr) int
fn C.execv(&char, &&char) int
fn C.pause() int
fn C._exit(int)
fn C.sync()
fn C.reboot(int) int

const qemu = $if amd64 { '/opt/qemu/qemu-system-x86_64' } $else { '/opt/qemu/qemu-system-aarch64' }
const cli = '/usr/bin/vinix-vm'
const home = '/home/developer'
const state = home + '/vm'
const installed_prefix = 'VINIX INSTALLED DEVELOPMENT:'
const host_ready = home + '/.vinix-vm-host-ready'
const x86_media_check = 'test "$(uname -m)" = x86_64 && test -b /dev/vda && test -b /dev/sr0 && grep "^/dev/sr0 .* iso9660 ro" /proc/mounts && test "$(cat /sys/block/vda/size)" = 131072'
const x86_disk_marker = 'vinix-x86-media'

fn mount_fs(source string, target string, kind string, flags u64, options string) ! {
	if unsafe { C.mount(source.str, target.str, kind.str, flags, voidptr(options.str)) } != 0 {
		return error('mount ${target}: ${os.last_error()}')
	}
}

fn ordinary_account() ! {
	if unsafe { C.setgroups(0, nil) } != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0 {
		return error('set account identity: ${os.last_error()}')
	}
	if os.getuid() != 1000 || os.getgid() != 1000 || os.geteuid() != 1000 || os.getegid() != 1000 {
		return error('wrong Vinix account identity')
	}
	os.setenv('HOME', home, true)
	os.setenv('PATH', '/usr/bin:/bin:/usr/sbin:/sbin', true)
}

fn launch(program string, arguments []string) &os.Process {
	mut child := os.new_process(program)
	child.set_args(arguments)
	child.run()
	return child
}

fn run(program string, arguments []string) ! {
	mut child := launch(program, arguments)
	defer { child.close() }
	child.wait()
	if child.code != 0 { return error('${program} ${arguments}: exit ${child.code}') }
}

fn wait_serial(mut manager os.Process, mut serial unix.StreamConn, connected bool, marker string, timeout int) ! {
	deadline := time.sys_mono_now() + u64(timeout) * u64(time.second)
	mut buffer := []u8{len: 4096}
	for time.sys_mono_now() < deadline {
		log := os.read_file(state + '/serial.log') or { '' }
		if log.contains(marker) { return }
		if log.contains('\nVINIX_NATIVE_FAILED') || !manager.is_alive() { break }
		if !connected || (serial.read(mut buffer) or { 0 }) == 0 { time.sleep(100 * time.millisecond) }
	}
	eprintln(os.read_file(state + '/qemu.log') or { '' })
	eprintln(os.read_file(state + '/serial.log') or { '' })
	return error('serial marker unavailable: ${marker}')
}

fn guest_session(action string, command string, marker string, timeout int, poweroff bool, check ?fn () !) ! {
	mut manager := launch(cli, [action, state])
	defer {
		if manager.is_alive() {
			run(cli, ['stop', state]) or { manager.signal_term() }
		}
		manager.wait()
		manager.close()
	}
	login_timeout := if check != none { 1200 } else {
		$if amd64 {
			$if vm_x86_extended_login ? { 1800 } $else { 1200 }
		} $else {
			$if installed_host ? { 480 } $else { 180 }
		}
	}
	interaction_timeout := $if installed_host ? { 60 } $else { 15 }
	mut serial := unix.StreamConn{}
	wait_serial(mut manager, mut serial, false, 'localhost login:', login_timeout)!
	println('NATIVE VM SERIAL LOGIN: ${action}')
	serial = unix.connect_stream(state + '/serial.sock')!
	defer { serial.close() or {} }
	serial.set_read_timeout(100 * time.millisecond)
	serial.set_write_timeout(5 * time.second)
	serial.write_string('root\r')!
	wait_serial(mut manager, mut serial, true, 'localhost:~#', interaction_timeout)!
	finish := if poweroff && check == none { ' && sync && poweroff' } else { '' }
	serial.write_string('${command} && printf "VINIX_NATIVE_%s\\n" ${marker}${finish} || printf "VINIX_NATIVE_%s\\n" FAILED\r')!
	wait_serial(mut manager, mut serial, true, 'VINIX_NATIVE_${marker}', timeout)!
	if verify := check {
		verify()!
		if poweroff { serial.write_string('sync && poweroff\r')! }
	}
	if poweroff {
		shutdown_timeout := $if installed_host ? { 90 } $else { 45 }
		deadline := time.sys_mono_now() + u64(shutdown_timeout) * u64(time.second)
		for manager.is_alive() && time.sys_mono_now() < deadline {
			time.sleep(100 * time.millisecond)
		}
		if manager.is_alive() { return error('guest did not power off after ${marker}') }
	} else {
		run(cli, ['stop', state])!
	}
	manager.wait()
	if manager.code != 0 { return error('VM manager failed to exit after ${marker}') }
	println(os.read_file(state + '/serial.log')!.all_after_last('Welcome to Alpine Linux'))
	os.rename(state + '/serial.log', state + '/${marker}.log')!
}

fn install_alpine() ! {
	install := 'test -b /dev/vda && test -r /media/cdrom/apks && '
		+ 'modprobe 9pnet_virtio && mkdir -p /mnt/install-packages && '
		+ 'mount -t 9p -o trans=virtio,version=9p2000.L,ro vinix-share /mnt/install-packages && '
		+ 'grep "^vinix-share /mnt/install-packages 9p ro," /proc/mounts && '
		+ 'echo /mnt/install-packages >> /etc/apk/repositories && apk add --no-progress busybox-extras && '
		+ 'ip link set lo up && busybox-extras httpd -p 127.0.0.1:18080 -h /mnt/install-packages && '
		+ r"sed -i 's|^/mnt/install-packages$|http://127.0.0.1:18080|' /etc/apk/repositories && apk update && "
		+ 'USE_EFI=1 ERASE_DISKS=/dev/vda KERNELOPTS="console=ttyAMA0,115200" '
		+ 'setup-disk -k virt -s 0 -m sys /dev/vda'
	install_timeout := $if installed_host ? { 900 } $else { 600 }
	guest_session('start-install', install, 'VM_DISK_INSTALLED', install_timeout, true, none)!
	os.rm(state + '/installer.iso')!
	guest_session('start', inner_root_check + r" && sed -i '\|^http://127[.]0[.]0[.]1:18080$|d' /etc/apk/repositories && "
		+ 'echo vinix-native-persistence > /root/vinix-disk-receipt',
		'VM_DISK_BOOTED', disk_check_timeout(), true, none)!
}

const inner_root_check = 'grep "^/dev/vda2 / ext4 rw" /proc/mounts && test ! -b /dev/sr0'

fn disk_check_timeout() int {
	return $if installed_host ? { 60 } $else { 15 }
}

fn check_disk() ! {
	run('/usr/bin/qemu-img', ['check', state + '/disk.qcow2'])!
}

fn verify_alpine() ! {
	guest_session('start', inner_root_check + ' && grep -x vinix-native-persistence /root/vinix-disk-receipt',
		'VM_DISK_PERSISTED', disk_check_timeout(), true, none)!
	check_disk()!
	println('NATIVE VM DISK INSTALL PASS: ordinary account installed Alpine and verified persistence across two media-free boots')
}

fn verify_guest_integration() ! {
	mut replies := map[string]string{}
	for action in guestsetup.queries {
		result := os.exec([cli, action, state])
		if result.exit_code != 0 { return error('${action} failed: ${result.output}') }
		replies[action] = result.output
		os.write_file(state + '/${action}.json', result.output)!
	}
	agent := guestsetup.check(replies)!
	println('NATIVE VM ALPINE AGENT: ${agent}, four queries, five allowed commands')
	port := '${guestsetup.installed_port:04X}'
	for table in ['/proc/net/tcp', '/proc/net/tcp6'] {
		mut matches := []string{}
		for line in os.read_file(table)!.split_into_lines() {
			fields := line.fields()
			if fields.len >= 4 && fields[3].to_upper() == '0A' && fields[1].to_upper().ends_with(':' + port) {
				matches << line.to_upper()
			}
		}
		if table.ends_with('tcp6') {
			if matches.len != 0 { return error('the forward opened an IPv6 listener') }
		} else {
			if matches.len != 1 || matches[0].fields()[1] != '0100007F:' + port {
				return error('expected one IPv4 loopback listener, found ${matches}')
			}
			os.write_file(state + '/loopback-listener.txt', matches[0] + '\n')!
		}
	}
	argv := ['/usr/bin/ssh', '-F', '/dev/null', '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes',
		'-o', 'IdentityAgent=none', '-o', 'StrictHostKeyChecking=yes', '-o',
		'UserKnownHostsFile=/opt/vm-known-hosts', '-o', 'GlobalKnownHostsFile=/dev/null', '-o',
		'ConnectTimeout=15', '-p', guestsetup.installed_port.str()]
	remote := ['vmcheck@127.0.0.1', guestsetup.readback]
	denied := os.exec([...argv, '-o', 'IdentityFile=none', ...remote])
	os.write_file(state + '/ssh-no-key.log', denied.output)!
	if denied.exit_code != 255 || !denied.output.contains('Permission denied (publickey)') {
		return error('unexpected unauthenticated SSH result: ${denied.output}')
	}
	readback := os.exec([...argv, '-i', '/opt/vm-client', ...remote])
	if readback.exit_code != 0 || readback.output != guestsetup.share_proof {
		return error('signed loopback SSH readback failed: ${readback.output}')
	}
	os.write_file(state + '/ssh-readback.txt', readback.output)!
	if os.read_file(guestsetup.installed_share + '/share-proof')! != guestsetup.share_proof {
		return error('Alpine changed the read-only Vinix share')
	}
	println('NATIVE VM SSH: loopback bound, no-key refusal and ordinary-account readback passed')
}

fn qualify_guest_integration() ! {
	path := state + '/config.json'
	mut config := json2.decode[map[string]json2.Any](os.read_file(path)!)!
	config['guest_agent'] = true
	config['network'] = true
	config['ssh_port'] = guestsetup.installed_port
	config['shared_directory'] = guestsetup.installed_share
	os.write_file(path, json2.encode(config) + '\n')!
	// setup-disk records the install share in the guest's fstab. Linux
	// allows one active mount for a VirtIO-9p channel.
	unmount := 'if grep -q "^vinix-share /install-packages 9p " /proc/mounts; then umount /install-packages; fi'
	guest_session('start', inner_root_check + ' && ' + unmount + ' && ' + guestsetup.mount,
		'VM_GUEST_INTEGRATION', 240, true, verify_guest_integration)!
	check_disk()!
}

fn provision() ! {
	ordinary_account()!
	run('/usr/bin/qemu-img', ['--version'])!
	started := time.sys_mono_now()
	run(cli, ['init', '/opt/vm.json', state])!
	println('NATIVE VM PROVISIONED: UID/GID 1000')
	println('NATIVE VM PROVISIONING SECONDS: ${(time.sys_mono_now() - started) / u64(time.second)}')
	if os.stat(state)!.mode & 0o777 != 0o700 { return error('state is not private') }
}

fn prepare_mounts() ! {
	if os.uname().sysname != 'Vinix' { return error('workload requires the Vinix kernel') }
	if !os.exists('/dev/null') { mount_fs('devtmpfs', '/dev', 'devtmpfs', 0, '')! }
	if !os.exists('/proc/self/status') { mount_fs('proc', '/proc', 'proc', 0, '')! }
	if !os.exists('/sys/devices') { mount_fs('sysfs', '/sys', 'sysfs', 0, '')! }
}

fn authorize_emulator() ! {
	mut status := 0
	// Use the real exec path as an ordinary account before granting mount policy.
	denial := C.fork()
	if denial == 0 {
		ordinary_account() or { C._exit(2) }
		os.setenv('VINIX_ALLOW_WX', '1', true)
		unsafe {
			args := [&char(qemu.str), &char(c'--version'), &char(nil)]!
			C.execv(&char(qemu.str), &args[0])
			C._exit(if C.errno == C.EPERM { 0 } else { 3 })
		}
	}
	if denial < 0 || C.waitpid(denial, &status, 0) != denial || status != 0 {
		return error('JIT denial check failed: ${status}')
	}
	println('NATIVE VM POLICY: unapproved JIT exec refused for UID/GID 1000')
	// Only the directory containing the pinned QEMU system binary allows JIT.
	mount_fs('/opt/qemu', '/opt/qemu', '', u64(C.MS_BIND), '')!
	mount_fs('none', '/opt/qemu', '', u64(C.MS_REMOUNT | C.MS_BIND | C.MS_RDONLY | C.MS_NOSUID | C.MS_NODEV), 'wxallowed')!
}

fn run_from_initramfs() ! {
	prepare_mounts()!
	os.chown(home, 1000, 1000)!
	os.chmod(home, 0o700)!
	authorize_emulator()!
	provision()!
	if os.exists('/opt/packages') {
		install_alpine()!
		verify_alpine()!
	} else {
		guest_session('start-install', 'test -b /dev/vda && test -r /media/cdrom/apks',
			'VM_BOOTED', 15, false, none)!
		println('NATIVE VM INSTALL BOOT PASS: ordinary account reached Alpine serial shell and stopped VM')
	}
}

fn installed_workflow(device u64, verify bool) ! {
	if verify {
		ordinary_account()!
	} else {
		provision()!
	}
	directory := os.lstat(state)!
	if directory.dev != device || directory.uid != 1000 || directory.gid != 1000
		|| directory.mode & 0o777 != 0o700 {
		return error('VM state must be private and live on the installed root')
	}
	println('NATIVE VM INSTALLED HOST: UID/GID 1000, device ${device}')
	$if amd64 {
		if verify {
			guest_session('start-install', x86_media_check +
				' && test "$(dd if=/dev/vda bs=1 skip=512 count=${x86_disk_marker.len} 2>/dev/null)" = ${x86_disk_marker}',
				'VM_X86_MEDIA_PERSISTED', 60, true, none)!
		} else {
			os.setenv('VINIX_ALLOW_WX', '1', true)
			run(qemu, ['--version'])!
			os.unsetenv('VINIX_ALLOW_WX')
			guest_session('start-install', x86_media_check +
				' && printf %s ${x86_disk_marker} | dd of=/dev/vda bs=512 seek=1 count=1 conv=sync 2>/dev/null && sync',
				'VM_X86_MEDIA_BOOTED', 60, true, none)!
		}
		check_disk()!
		return
	}
	if verify {
		if os.exists(state + '/installer.iso') { return error('installer media remains in the VM state') }
		$if vm_guest_integration ? {
			// The retry may reuse the completed readback from the preceding
			// media-free boot when an integration boot timed out.
			persisted := os.read_file(state + '/VM_DISK_PERSISTED.log') or { '' }
			if persisted.split_into_lines().any(it.trim_space() == 'VINIX_NATIVE_VM_DISK_PERSISTED') {
				check_disk()!
			} else {
				verify_alpine()!
			}
			qualify_guest_integration()!
		} $else {
			verify_alpine()!
		}
	} else {
		install_alpine()!
		check_disk()!
	}
}

fn run_from_installed_disk() !string {
	prepare_mounts()!
	mounts := os.read_file('/proc/mounts')!.split_into_lines()
	roots := mounts.filter(it.starts_with('/dev/root / ext2 '))
	if roots.len == 0 { return 'REFUSED LIVE ROOT' }
	if roots.len != 1 { return error('ambiguous installed root mount') }
	println('${installed_prefix} MOUNT ${roots[0]}')
	device := (os.stat('/')!).dev
	arch_inputs := $if amd64 { ['/opt/code.fd', '/opt/vars.fd'] } $else { ['/opt/packages/aarch64/APKINDEX.tar.gz'] }
	for path in ['/sbin/init', qemu, cli, '/usr/bin/qemu-img', '/opt/vm.json', '/opt/installer.iso',
		...arch_inputs] {
		info := os.stat(path)!
		if info.dev != device || info.uid != 0 || info.gid != 0 || info.mode & 0o022 != 0 {
			return error('unexpected installed input device, owner, or mode: ${path}')
		}
	}
	if !os.exists(host_ready) {
		os.mkdir_all(home)!
		os.chown(home, 1000, 1000)!
		os.chmod(home, 0o700)!
		os.write_file(host_ready, 'installed Vinix host\n')!
		return 'INSTALLED ROOT'
	}
	verify := os.exists(state)
	$if vm_guest_integration ? {
		for key in ['/opt/vm-client', guestsetup.installed_share + '/host'] {
			stat := os.lstat(key)!
			if stat.get_filetype() != .regular || stat.mode & 0o777 != 0o600 {
				return error('test key requires a private regular file: ${key}')
			}
			os.chown(key, 1000, 1000)!
		}
	}
	authorize_emulator()!
	pid := C.fork()
	if pid < 0 { return error('could not start the ordinary developer') }
	if pid == 0 {
		installed_workflow(device, verify) or {
			eprintln('${installed_prefix} FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := 0
	if C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('ordinary developer failed with status ${status}')
	}
	return if verify { 'PASS' } else { 'BUILT' }
}

fn main() {
	$if installed_host ? {
		message := run_from_installed_disk() or {
			eprintln('${installed_prefix} FAIL ${err}')
			return
		}
		C.sync()
		println('${installed_prefix} ${message}')
		if C.reboot(C.RB_POWER_OFF) != 0 { eprintln('${installed_prefix} FAIL power off') }
	} $else {
		run_from_initramfs() or { eprintln('NATIVE VM INSTALL BOOT FAIL: ${err}') }
	}
	for { C.pause() }
}
