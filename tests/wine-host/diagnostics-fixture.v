// SPDX-License-Identifier: GPL-2.0-or-later
// Staged in place of the desktop entry point for a native Vinix QEMU run.
module main

import desktop.diagnosticlog
import json2
import os
import time
import tools.packages.x11auth

#include <signal.h>
#include <sys/reboot.h>
#include <sys/wait.h>

fn C.setgid(u32) int
fn C.setuid(u32) int

const x11_fixture_home = '/home/x11-fixture'
const x11_fixture_client = '/usr/bin/xclock'
const x11_fixture_diagnostics = '/usr/bin/vinix-diagnostics'
const x11_fixture_scenario = 'hosted-x11-diagnostics'

struct ObservedHostedChild {
	pid     int
	display string
}

fn fixture_hosted_child(parent int, name string, authority string) ?ObservedHostedChild {
	entries := os.ls('/proc') or { return none }
	defer { unsafe { entries.free() } }
	for entry in entries {
		pid := entry.int()
		if pid <= 1 { continue }
		status := os.read_file('/proc/${pid}/status') or { continue }
		defer { unsafe { status.free() } }
		if !status.contains('PPid:\t${parent}\n') || !status.contains('Uid:\t1000\t1000\t1000\t1000\n')
			|| status.contains('State:\tZ') {
			continue
		}
		command := os.read_file('/proc/${pid}/cmdline') or { continue }
		defer { unsafe { command.free() } }
		if !command.starts_with(name + '\x00') { continue }
		if authority == '' { return ObservedHostedChild{pid, ''} }
		if command.contains('\x00-auth\x00' + authority + '\x00') {
			display := command.all_after('\x00').all_before('\x00')
			if display.starts_with(':') { return ObservedHostedChild{pid, display} }
		}
	}
	return none
}

fn fixture_wait_for_reply(mut app HostedX11App) ! {
	end := monotonic_millis() + 20_000
	for monotonic_millis() < end {
		now := monotonic_millis()
		if app.poll_host(x11_fixture_home, now) { return error('bridge exited before replying') }
		if app.health.active && app.health.deadline == 0 && app.health.probe_at > now { return }
		if app.health.fd < 0 { return error('production health channel closed before a reply') }
		time.sleep(20 * time.millisecond)
	}
	return error('timed out waiting for authenticated X server reply')
}

fn fixture_hosted_events() ![]diagnosticlog.Event {
	path := x11_fixture_home + '/.vinix-diagnostics/events.jsonl'
	if !os.exists(path) { return []diagnosticlog.Event{} }
	info := os.lstat(path)!
	if info.uid != 1000 || info.mode & 0o177777 != 0o100600 || os.file_size(path) > 32768 {
		return error('session diagnostics file is not private and bounded')
	}
	mut events := []diagnosticlog.Event{}
	for line in os.read_file(path)!.split_into_lines() {
		events << json2.decode[diagnosticlog.Event](line)!
	}
	return events
}

fn fixture_wait_for_timeout(mut app HostedX11App, bridge int) ! {
	end := monotonic_millis() + hosted_health_interval_ms + hosted_health_deadline_ms + 10_000
	for monotonic_millis() < end {
		now := monotonic_millis()
		if app.poll_host(x11_fixture_home, now) {
			return error('bridge died while Xvfb was stopped')
		}
		if app.health.reported {
			if !app.health.active || app.health.deadline <= 0 || app.health.deadline > now {
				return error('bridge timeout did not have an expired in-flight probe')
			}
			for _ in 0 .. 10 {
				if app.poll_host(x11_fixture_home, monotonic_millis()) {
					return error('bridge died after timeout')
				}
				time.sleep(20 * time.millisecond)
			}
			events := fixture_hosted_events()!
			if events.len != 1 || events[0].kind != .application_response_timeout
				|| events[0].component != 'x11-host' || events[0].pid != bridge
				|| events[0].value != hosted_health_deadline_ms {
				return error('the live bridge did not record exactly one private timeout')
			}
			return
		}
		time.sleep(20 * time.millisecond)
	}
	return error('stopped Xvfb did not produce a bridge timeout')
}

fn fixture_clock_painted(path string) bool {
	surface := open_xwd_surface(path) or { return false }
	defer { surface.close() }
	background := surface.pixel(surface.width - 1, surface.height - 1)
	for y := 0; y < surface.height; y += 4 {
		for x := 0; x < surface.width; x += 4 {
			if surface.pixel(x, y) != background { return true }
		}
	}
	return false
}

fn fixture_crash_xclock(mut app HostedX11App, client int, server ObservedHostedChild) ! {
	if C.kill(client, C.SIGSEGV) != 0 { return error('could not signal the observed xclock child') }
	end := monotonic_millis() + 15_000
	for !app.poll_host(x11_fixture_home, monotonic_millis()) {
		if monotonic_millis() >= end { return error('bridge did not reap the crashed X11 client') }
		time.sleep(20 * time.millisecond)
	}
	if app.host_pid != -1 || app.input_fd != -1 || app.health.fd != -1 || app.host_status_fd != -1
		|| os.exists(app.directory) || os.exists('/tmp/.X11-unix/X' + server.display[1..])
		|| os.exists('/proc/${server.pid}/status') || os.exists('/proc/${client}/status') {
		return error('bridge reaping left a descriptor, process or private X11 surface behind')
	}
	events := fixture_hosted_events()!
	if events.len != 2 || events[1].kind != .process_crash || events[1].component != 'fixture-xclock'
		|| events[1].pid != client || events[1].value != C.SIGSEGV {
		return error('crash record did not match the actual X11 client wait status')
	}
	expected := diagnosticlog.Summary{
		events: [diagnosticlog.Count{.process_crash, 1},
			diagnosticlog.Count{.application_response_timeout, 1}]
	}
	mut exporter := os.new_process(x11_fixture_diagnostics)
	defer { exporter.close() }
	exporter.set_args(['export'])
	exporter.set_redirect_stdio_merged()
	exporter.run()
	output := exporter.stdout_slurp()
	exporter.wait()
	if exporter.code != 0 || output != json2.encode(expected) + '\n' {
		return error('diagnostic export did not contain only the two event counts (${exporter.code}): ${output}')
	}
}

fn fixture_ordinary_x11() ! {
	if C.getuid() != 1000 || C.geteuid() != 1000 || desktop_home != x11_fixture_home
		|| !os.exists('/dev/processes') {
		return error('fixture requires a native Vinix session as UID 1000')
	}
	root := desktop_hosted_x11_root() or { return error('could not prepare ordinary X11 private parent') }
	directory := root + '/diagnostics-qualification'
	child := desktop_spawn_wine_host(directory, 480, 320, x11_fixture_client, false, false, false) or {
		return error('could not start the production desktop bridge launcher')
	}
	mut app := HostedX11App{
		host_pid:             child.pid
		input_fd:             child.input
		host_status_fd:       child.status
		health:               HostedHealth{ fd: child.health, probe_at: monotonic_millis() + hosted_health_announcement_ms }
		diagnostic_component: 'fixture-xclock'
		directory:            directory
	}
	bridge := app.host_pid
	defer {
		if app.host_pid > 1 {
			app.close_app()
			_ = desktop_wait_child(bridge)
		}
		if os.exists(directory + '.log') {
			println('HWTEST INFO bridge log: ' + (os.read_file(directory + '.log') or { '' }))
		}
	}
	fixture_wait_for_reply(mut app)!
	authority := directory + '/Xauthority'
	server := fixture_hosted_child(bridge, 'Xvfb', authority) or { return error('owned Xvfb child is absent') }
	client := fixture_hosted_child(bridge, x11_fixture_client, '') or { return error('owned xclock child is absent') }
	if !x11auth.admit(c'/', authority.str, server.display.str, 1000, 0) || fixture_hosted_events()!.len != 0 {
		return error('healthy bridge did not open a private authenticated framebuffer')
	}
	paint_deadline := monotonic_millis() + 5000
	for !fixture_clock_painted(directory + '/Xvfb_screen0') {
		if monotonic_millis() >= paint_deadline {
			return error('xclock did not paint its actual window')
		}
		time.sleep(20 * time.millisecond)
	}
	mut stopped := false
	defer { if stopped { C.kill(server.pid, C.SIGCONT) } }
	if C.kill(server.pid, C.SIGSTOP) != 0 { return error('could not stop the observed Xvfb child') }
	stopped = true
	end := monotonic_millis() + 3000
	for {
		status := os.read_file('/proc/${server.pid}/status')!
		defer { unsafe { status.free() } }
		if status.contains('State:\tT') { break }
		if monotonic_millis() >= end { return error('Xvfb did not reach the stopped state') }
		time.sleep(20 * time.millisecond)
	}
	fixture_wait_for_timeout(mut app, bridge)!
	if C.kill(server.pid, C.SIGCONT) != 0 {
		return error('could not resume the observed Xvfb child')
	}
	stopped = false
	fixture_wait_for_reply(mut app)!
	if app.health.reported { return error('late real reply did not reset probe state') }
	fixture_crash_xclock(mut app, client.pid, server)!
	fixture_client_ping()!
}

fn fixture_init_x11() ! {
	os.chmod('/tmp', 0o1777)!
	for dir in ['/run/user/1000', x11_fixture_home] {
		os.mkdir_all(dir)!
		os.chmod(dir, 0o700)!
		os.chown(dir, 1000, 1000)!
	}
	sockets := x11auth.prepare_socket_parent(c'/', 0)
	if sockets < 0 { return error('could not prepare trusted X11 socket directory') }
	C.close(sockets)
	mut output := [2]i32{}
	if C.pipe(&output[0]) != 0 { return error('could not open fixture output pipe') }
	pid := C.fork()
	if pid < 0 {
		C.close(output[0])
		C.close(output[1])
		return error('could not start ordinary X11 diagnostic fixture')
	}
	if pid == 0 {
		C.close(output[0])
		C.dup2(output[1], 1)
		C.dup2(output[1], 2)
		C.close(output[1])
		os.setenv('HOME', x11_fixture_home, true)
		if C.setgid(1000) != 0 || C.setuid(1000) != 0 { C._exit(1) }
		os.execvp('/sbin/init', ['--x11-diagnostics-account']) or { eprintln(err) }
		C._exit(1)
	}
	C.close(output[1])
	mut buffer := [4096]u8{}
	for {
		count := C.read(output[0], unsafe { &buffer[0] }, buffer.len)
		if count < 0 && C.errno == C.EINTR { continue }
		if count <= 0 { break }
		C.write(2, unsafe { &buffer[0] }, u32(count))
	}
	C.close(output[0])
	if desktop_wait_child(pid) != 0 { return error('ordinary X11 diagnostic fixture failed') }
}

fn main() {
	if os.args == ['/sbin/init', '--x11-diagnostics-account'] {
		fixture_ordinary_x11() or {
			eprintln('HWTEST FAIL ${x11_fixture_scenario}: ${err.msg()}')
			exit(1)
		}
		return
	}
	console := $if arm64 { c'/dev/console' } $else { c'/dev/com1' }
	fd := C.open(console, C.O_WRONLY)
	if fd >= 0 {
		C.dup2(fd, 1)
		C.dup2(fd, 2)
		if fd > 2 { C.close(fd) }
	}
	println('HWTEST START ' + x11_fixture_scenario)
	fixture_init_x11() or {
		eprintln('HWTEST FAIL ${x11_fixture_scenario}: ${err.msg()}')
		C.reboot(C.RB_POWER_OFF)
		return
	}
	println('HWTEST INFO hosted X11 authenticated reply, stalled server timeout, and late reply PASS')
	println('HWTEST INFO hosted X11 actual client crash, reaping, and redacted export PASS')
	println('HWTEST INFO hosted X11 EWMH ping recovery, server stall, and replacement controls PASS')
	println('HWTEST PASS ' + x11_fixture_scenario)
	C.reboot(C.RB_POWER_OFF)
}
