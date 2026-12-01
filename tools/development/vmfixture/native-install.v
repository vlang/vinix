// SPDX-License-Identifier: GPL-2.0-or-later
module main

import net.unix
import os
import time

#include <errno.h>
#include <grp.h>
#include <sys/mount.h>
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

const qemu = '/opt/qemu/qemu-system-aarch64'
const cli = '/usr/bin/vinix-vm'
const state = '/home/developer/vm'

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
	os.setenv('HOME', '/home/developer', true)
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

fn wait_serial(mut manager os.Process, marker string, timeout int) ! {
	deadline := time.sys_mono_now() + u64(timeout) * u64(time.second)
	for time.sys_mono_now() < deadline {
		log := os.read_file(state + '/serial.log') or { '' }
		if log.contains(marker) { return }
		if log.contains('\nVINIX_NATIVE_FAILED') || !manager.is_alive() { break }
		time.sleep(200 * time.millisecond)
	}
	eprintln(os.read_file(state + '/qemu.log') or { '' })
	eprintln(os.read_file(state + '/serial.log') or { '' })
	return error('serial marker unavailable: ${marker}')
}

fn guest_session(action string, command string, marker string, timeout int, poweroff bool) ! {
	mut manager := launch(cli, [action, state])
	defer {
		if manager.is_alive() {
			run(cli, ['stop', state]) or { manager.signal_term() }
		}
		manager.wait()
		manager.close()
	}
	wait_serial(mut manager, 'localhost login:', 180)!
	mut serial := unix.connect_stream(state + '/serial.sock')!
	defer { serial.close() or {} }
	serial.write_string('root\r')!
	wait_serial(mut manager, 'localhost:~#', 15)!
	finish := if poweroff { ' && sync && poweroff' } else { '' }
	serial.write_string('${command} && printf "VINIX_NATIVE_%s\\n" ${marker}${finish} || printf "VINIX_NATIVE_%s\\n" FAILED\r')!
	wait_serial(mut manager, 'VINIX_NATIVE_${marker}', timeout)!
	if poweroff {
		deadline := time.sys_mono_now() + u64(45 * time.second)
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

fn disk_workflow() ! {
	install := 'test -b /dev/vda && test -r /media/cdrom/apks && '
		+ 'modprobe 9pnet_virtio && mkdir -p /mnt/install-packages && '
		+ 'mount -t 9p -o trans=virtio,version=9p2000.L,ro vinix-share /mnt/install-packages && '
		+ 'grep "^vinix-share /mnt/install-packages 9p ro," /proc/mounts && '
		+ 'echo /mnt/install-packages >> /etc/apk/repositories && apk add --no-progress busybox-extras && '
		+ 'ip link set lo up && busybox-extras httpd -p 127.0.0.1:18080 -h /mnt/install-packages && '
		+ r"sed -i 's|^/mnt/install-packages$|http://127.0.0.1:18080|' /etc/apk/repositories && apk update && "
		+ 'USE_EFI=1 ERASE_DISKS=/dev/vda KERNELOPTS="console=ttyAMA0,115200" '
		+ 'setup-disk -k virt -s 0 -m sys /dev/vda'
	guest_session('start-install', install, 'VM_DISK_INSTALLED', 600, true)!
	os.rm(state + '/installer.iso')!
	root_check := 'grep "^/dev/vda2 / ext4 rw" /proc/mounts && test ! -b /dev/sr0'
	guest_session('start', root_check + r" && sed -i '\|^http://127[.]0[.]0[.]1:18080$|d' /etc/apk/repositories && "
		+ 'echo vinix-native-persistence > /root/vinix-disk-receipt',
		'VM_DISK_BOOTED', 15, true)!
	guest_session('start', root_check + ' && grep -x vinix-native-persistence /root/vinix-disk-receipt',
		'VM_DISK_PERSISTED', 15, true)!
	run('/usr/bin/qemu-img', ['check', state + '/disk.qcow2'])!
	println('NATIVE VM DISK INSTALL PASS: ordinary account installed Alpine and verified persistence across two media-free boots')
}

fn install_workflow() ! {
	ordinary_account()!
	run('/usr/bin/qemu-img', ['--version'])!
	run(cli, ['init', '/opt/vm.json', state])!
	println('NATIVE VM PROVISIONED: UID/GID 1000')
	if os.stat(state)!.mode & 0o777 != 0o700 { return error('state is not private') }
	if os.exists('/opt/packages') {
		disk_workflow()!
	} else {
		guest_session('start-install', 'test -b /dev/vda && test -r /media/cdrom/apks',
			'VM_BOOTED', 15, false)!
		println('NATIVE VM INSTALL BOOT PASS: ordinary account reached Alpine serial shell and stopped VM')
	}
}

fn native_control() ! {
	if os.uname().sysname != 'Vinix' { return error('workload requires the Vinix kernel') }
	if !os.exists('/dev/null') { mount_fs('devtmpfs', '/dev', 'devtmpfs', 0, '')! }
	if !os.exists('/proc/self/status') { mount_fs('proc', '/proc', 'proc', 0, '')! }
	if !os.exists('/sys/devices') { mount_fs('sysfs', '/sys', 'sysfs', 0, '')! }
	os.chown('/home/developer', 1000, 1000)!
	os.chmod('/home/developer', 0o700)!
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
	install_workflow()!
}

fn main() {
	native_control() or { eprintln('NATIVE VM INSTALL BOOT FAIL: ${err}') }
	for { C.pause() }
}
