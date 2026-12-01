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
		if !manager.is_alive() { break }
		time.sleep(200 * time.millisecond)
	}
	eprintln(os.read_file(state + '/qemu.log') or { '' })
	eprintln(os.read_file(state + '/serial.log') or { '' })
	return error('serial marker unavailable: ${marker}')
}

fn install_workflow() ! {
	ordinary_account()!
	run('/usr/bin/qemu-img', ['--version'])!
	run(cli, ['init', '/opt/vm.json', state])!
	println('NATIVE VM PROVISIONED: UID/GID 1000')
	if os.stat(state)!.mode & 0o777 != 0o700 { return error('state is not private') }
	mut manager := launch(cli, ['start-install', state])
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
	serial.write_string('test -b /dev/vda && test -r /media/cdrom/apks && printf "VINIX_NATIVE_%s\\n" VM_BOOTED\r')!
	wait_serial(mut manager, 'VINIX_NATIVE_VM_BOOTED', 15)!
	println(os.read_file(state + '/serial.log')!.all_after_last('Welcome to Alpine Linux'))
	run(cli, ['stop', state])!
	manager.wait()
	if manager.code != 0 { return error('VM manager failed to stop cleanly') }
	println('NATIVE VM INSTALL BOOT PASS: ordinary account reached Alpine serial shell and stopped VM')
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
