// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import os

#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.ioctl(int, u64, ...int) int
fn C.reboot(int) int
fn C.waitpid(int, &int, int) int
fn C.setgid(u32) int
fn C.setuid(u32) int

const program = '/usr/bin/vinix-diagnostics'
const app_fixture = '/usr/bin/vinix-app-diagnostics-fixture'
const private_home = '/home/ordinary'
const system_log = '/var/log/vinix-diagnostics/events.jsonl'
const serial_device = $if arm64 { c'/dev/console' } $else { c'/dev/com1' }

fn report(line string) {
	fd := C.open(serial_device, C.O_WRONLY | C.O_CLOEXEC, 0)
	text := line + '\n'
	C.write(if fd >= 0 { fd } else { 1 }, text.str, uint(text.len))
	if fd >= 0 { C.close(fd) }
}

fn run(command string, args []string) os.Result {
	mut child := os.new_process(command)
	defer { child.close() }
	child.set_args(args)
	child.set_redirect_stdio()
	child.run()
	combined := child.stdout_slurp() + child.stderr_slurp()
	child.wait()
	return os.Result{ exit_code: child.code, output: combined }
}

fn ordinary() bool {
	if C.setgid(1000) != 0 || C.setuid(1000) != 0 || C.geteuid() != 1000 {
		return false
	}
	if _ := os.read_file(system_log) {
		return false
	}
	denial := run(program, ['show', '--system'])
	if denial.exit_code != 1 || !denial.output.contains('require root') {
		return false
	}
	os.setenv('HOME', private_home, true)
	journal := diagnosticlog.session(private_home) or { return false }
	journal.append(diagnosticlog.event(.service_started, 'private-unit', 1122, 0)) or { return false }
	show := run(program, ['show'])
	exported := run(program, ['export'])
	if show.exit_code != 0 || !show.output.contains('private-unit') || exported.exit_code != 0
		|| !exported.output.contains('service_started') || exported.output.contains('private-unit') {
		return false
	}
	if os.exists(app_fixture) {
		checked := run(app_fixture, ['--app-diagnostics-integration', '--require-vinix'])
		if checked.exit_code != 0 || !checked.output.contains('APP DIAGNOSTICS PASS') {
			report('application diagnostics fixture exit ${checked.exit_code}: ${checked.output}')
			return false
		}
	}
	return true
}

fn test_guest() ! {
	console := C.open(c'/dev/console', C.O_RDONLY | C.O_CLOEXEC, 0)
	if console < 0 {
		return error('cannot open console')
	}
	defer { C.close(console) }
	// Use the same console transition as the compositor's first presentation.
	if C.ioctl(console, 0x4b3a, 1) != 0 {
		return error('cannot switch the test console to graphics mode')
	}
	defer { C.ioctl(console, 0x4b3a, 0) }
	boot := '/usr/libexec/vinix-diagnostics-boot'
	os.symlink(program, boot)!
	result := run(boot, [])
	if result.exit_code != 0 || result.output != '' {
		return error('boot helper failed: ${result.output}')
	}
	journal := diagnosticlog.system()!
	journal.append(diagnosticlog.event(.process_crash, 'private-service', 1177, 11))!
	show := run(program, ['show'])
	if show.exit_code != 0 || !show.output.contains('boot_started') || !show.output.contains('desktop_ready')
		|| !show.output.contains('private-service') {
		return error('missing private boot and crash records: ${show.output}')
	}
	exported := run(program, ['export'])
	if exported.exit_code != 0 || !exported.output.contains('process_crash') || exported.output.contains('private-service')
		|| exported.output.contains('1177') || exported.output.contains('time_unix') {
		return error('incorrect aggregate export: ${exported.output}')
	}
	os.chown(private_home, 1000, 1000)!
	child := C.fork()
	if child == 0 {
		C._exit(if ordinary() { 0 } else { 1 })
	}
	mut status := 0
	if child < 0 || C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary-user diagnostics scope failed')
	}
	if os.exists(app_fixture) {
		report('HWTEST APP DIAGNOSTICS PASS')
	}
}

fn main() {
	scenario := os.read_file('/etc/hwtest-scenario') or { 'diagnostics' }
	name := scenario.trim_space()
	report('HWTEST START ${name}')
	test_scenario(name) or {
		report('HWTEST FAIL ${name}: ${err.msg()}')
		C.reboot(0x4321fedc)
		return
	}
	report('HWTEST PASS ${name}')
	C.reboot(0x4321fedc)
}

fn test_scenario(name string) ! {
	match name {
		'diagnostics' { test_guest()! }
		'process-diagnostics' { test_process_guest()! }
		else { return error('unknown diagnostics scenario') }
	}
}
