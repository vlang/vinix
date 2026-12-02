// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

#include <sys/reboot.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <errno.h>
#include <unistd.h>
#include <fcntl.h>

fn C.reboot(int) int
fn C.sync()
fn C.execv(&char, &&char) int
fn C.waitpid(int, &int, int) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.ioctl(int, u64, ...int) int

const boot_probe = '/usr/libexec/vinix-diagnostics-boot'
const ready_command = '/usr/bin/vinix-admin'

fn report(message string) {
	serial := C.open(c'/dev/com1', C.O_WRONLY)
	if serial < 0 { println(message); return }
	line := message + '\n'
	C.write(serial, line.str, uint(line.len))
	C.close(serial)
}

fn verify() ! {
	release := os.read_file('/etc/vinix-release')!.trim_space()
	mut root := ''
	for line in os.read_file('/proc/mounts')!.split_into_lines() {
		fields := line.fields()
		if fields.len >= 3 && fields[1] == '/' { root = fields[2] }
	}
	if root == 'tmpfs' {
		report('VINIX SLOT LIVE ${release}')
		return
	}
	if root != 'ext2' || os.read_file('/.vinix-image-id')!.trim_space() == '' {
		return error('expected a prepared installed ext2 root')
	}
	admin := os.is_file('/usr/bin/vinix-admin')
	slot := os.read_file('/proc/vinix_installed_slot') or { '' }
	if admin && slot == '' {
		if !os.is_file('/.vinix-source-image-id') {
			return error('installer did not retain the signed source marker')
		}
		mut receipt := os.new_process('/usr/bin/vinix-admin')
		defer { receipt.close() }
		receipt.set_args(['updates', 'installed-receipt', '1'.repeat(64)])
		receipt.set_redirect_stdio()
		receipt.wait()
		if receipt.code != 1 || receipt.stdout_slurp() != ''
			|| !receipt.stderr_slurp().contains('after a disk-only boot') {
			return error('installation boot produced an installed-slot receipt')
		}
		report('INSTALLED RECEIPT REFUSED DURING INSTALLATION')
		if os.is_file(boot_probe) {
			code, output, diagnostic := capture(ready_command, ['updates', 'installed-ready',
				'1'.repeat(64)])
			if code != 1 || output != '' || !diagnostic.contains('after a disk-only boot') {
				return error('installation boot produced an installed-readiness receipt')
			}
		}
	}
	path := '/root/persistent-slot-marker'
	marker := 'private data for ${release}\n'
	if os.exists(path) {
		if os.read_file(path)! != marker { return error('wrong persistent marker') }
		report('VINIX SLOT EXISTING ${release}')
	} else {
		os.write_file(path, marker)!
		C.sync()
		report('VINIX SLOT CREATED ${release}')
	}
	if admin && slot != '' {
		capture_receipt()!
	}
}

fn capture_receipt() ! {
	serial := C.open(c'/dev/com1', C.O_RDWR | C.O_CLOEXEC)
	if serial < 0 { return error('cannot open receipt serial port') }
	defer { C.close(serial) }
	ready := 'INSTALLED RECEIPT READY\n'
	if C.write(serial, ready.str, uint(ready.len)) != ready.len { return error('cannot announce receipt') }
	mut nonce := [65]u8{}
	read_serial(serial, unsafe { &nonce[0] }, 1)!
	mode := nonce[0]
	if mode == `A` { return serve_ssh_health(serial, true) }
	live := mode in [`+`, `!`]
	ssh := mode == `S`
	start := if live || ssh { 0 } else { 1 }
	read_serial(serial, unsafe { &nonce[start] }, nonce.len - start)!
	validate_nonce(mut nonce)!
	path := c'/usr/bin/vinix-admin'
	pid := C.fork()
	if pid < 0 { return os.error_posix() }
	if pid == 0 {
		if C.dup2(serial, 1) < 0 || C.dup2(serial, 2) < 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0 {
			C._exit(126)
		}
		mut args := [path, c'updates', c'installed-receipt', unsafe { &char(&nonce[0]) }, &char(unsafe { nil })]!
		C.execv(path, unsafe { &args[0] })
		C._exit(127)
	}
	mut status := 0
	if C.waitpid(pid, &status, 0) != pid || status != 0 { return error('guest installed-receipt failed') }
	if os.is_file(boot_probe) {
		capture_ready(unsafe { tos(&nonce[0], 64) })!
	}
	if live { serve_live_health(serial, mode == `!`)! }
	if ssh { serve_ssh_health(serial, false)! }
}

fn capture(command string, args []string) (int, string, string) {
	mut child := os.new_process(command)
	defer { child.close() }
	child.set_args(args)
	child.set_redirect_stdio()
	child.run()
	output := child.stdout_slurp()
	diagnostic := child.stderr_slurp()
	child.wait()
	return child.code, output, diagnostic
}

fn capture_ready(challenge string) ! {
	args := ['updates', 'installed-ready', challenge]
	// The installed root can contain a persistent desktop event from its
	// previous boot. It must never establish readiness for the current boot.
	code, output, diagnostic := capture(ready_command, args)
	if code != 1 || output != '' || !diagnostic.contains('no desktop first-frame record') {
		return error('installed readiness was available before the current desktop probe: ${diagnostic}')
	}
	if log := os.read_file('/var/log/vinix-diagnostics/events.jsonl') {
		if log.contains('"desktop_ready"') { report('INSTALLED READY REFUSED PREVIOUS BOOT RECORD') }
	}

	probe_first_frame()!

	pid := C.fork()
	if pid < 0 { return os.error_posix() }
	if pid == 0 {
		if C.setgid(1000) != 0 || C.setuid(1000) != 0 { C._exit(2) }
		denied, stdout, stderr := capture(ready_command, args)
		C._exit(if denied == 1 && stdout == '' && stderr.contains('system diagnostics require root') {
			0
		} else {
			1
		})
	}
	mut status := 0
	if C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('ordinary account could obtain a readiness receipt')
	}
	report('INSTALLED READY REFUSED ORDINARY USER')
	ready, receipt, ready_error := capture(ready_command, args)
	if ready != 0 || ready_error != '' || receipt.split_into_lines().len != 1 {
		return error('could not obtain the installed readiness receipt: ${ready_error}')
	}
	report('INSTALLED READY RECEIPT ' + receipt.trim_space())
}

fn probe_first_frame() ! {
	console := C.open(c'/dev/console', C.O_RDONLY | C.O_CLOEXEC, 0)
	if console < 0 { return error('cannot open the guest console for the first-frame control') }
	defer {
		C.ioctl(console, 0x4b3a, 0)
		C.close(console)
	}
	// Exercise the production helper on the console transition used by the desktop.
	if C.ioctl(console, 0x4b3a, 1) != 0 { return error('could not switch the guest console') }
	watched, _, watch_error := capture(boot_probe, [])
	if watched != 0 || watch_error != '' { return error('desktop probe failed: ${watch_error}') }
}

fn main() {
	verify() or { report('VINIX SLOT FAIL ${err}') }
	C.sync()
	C.reboot(0x4321fedc)
}
