// SPDX-License-Identifier: GPL-2.0-or-later
// Boot this as PID 1 with the three static service executables in /usr/bin.
module main

import desktop.diagnosticlog
import desktop.sessioncore
import desktop.sessionipc
import json2
import os
import time

fn C.setuid(u32) int
fn C.setgid(u32) int

fn wait_ready() {
	for _ in 0 .. 100 {
		if sessionipc.session_call_ok('ping', []) { return }
		time.sleep(50 * time.millisecond)
	}
	panic('session broker did not become ready')
}

fn command_line(pid int) string {
	return (os.read_file('/proc/${pid}/cmdline') or { '' }).replace('\x00', ' ')
}

fn wait_identity(pid int, name string) {
	for _ in 0 .. 100 {
		if command_line(pid).contains('/usr/bin/' + name) { return }
		time.sleep(50 * time.millisecond)
	}
	panic('wrong service process identity: ${pid}: ${command_line(pid)}')
}

fn clock_runner() int {
	for _ in 0 .. 100 {
		record := sessionipc.session_call('services', []) or { '' }
		for line in record.split_into_lines() {
			f := sessioncore.fields(line) or { continue }
			if f.count == 8 && f.values[0] == 'service' {
				pid := int(sessioncore.number(f.values[4], 1, 2147483647) or { continue })
				return pid
			}
		}
		time.sleep(50 * time.millisecond)
	}
	panic('clock service did not start')
}

fn clock_child(guardian int) int {
	for _ in 0 .. 100 {
		for entry in os.ls('/proc') or { []string{} } {
			pid := entry.int()
			if pid <= 1 { continue }
			stat := os.read_file('/proc/${pid}/stat') or { continue }
			end := stat.last_index(') ') or { continue }
			fields := stat[end + 2..].split(' ')
			if fields.len > 1 && fields[1].int() == guardian && command_line(pid).contains('vinix-timesync') {
				return pid
			}
		}
		time.sleep(50 * time.millisecond)
	}
	panic('clock worker was not a separate executable below its runner')
}

fn wait_gone(pids []int) {
	for _ in 0 .. 100 {
		mut status := i32(0)
		for C.waitpid(-1, &status, C.WNOHANG) > 0 {
		}
		if pids.all(C.kill(it, 0) != 0) { return }
		time.sleep(50 * time.millisecond)
	}
	panic('service processes survived shutdown: ${pids}')
}

fn wait_restart_limit() {
	for _ in 0 .. 100 {
		record := sessionipc.session_call('services', []) or { '' }
		for line in record.split_into_lines() {
			f := sessioncore.fields(line) or { continue }
			if f.count == 8 && f.values[0] == 'service' && f.values[3].int() == int(sessioncore.ServiceState.failed)
				&& f.values[4] == '0' && f.values[7] == '3' {
				return
			}
		}
		time.sleep(20 * time.millisecond)
	}
	panic('failed spawns did not exhaust the service retry budget')
}

fn desktop_health_command(state string, status int) ! {
	mut probe := os.new_process('/usr/bin/vinix-session')
	defer { probe.close() }
	probe.set_args(['--desktop-health'])
	probe.set_redirect_stdio_merged()
	probe.run()
	output := probe.stdout_slurp()
	probe.wait()
	if probe.code != status || output.trim_space() != '{"version":1,"state":"${state}"}' {
		return error('desktop health expected ${state} (${status}), got ${output.trim_space()} (${probe.code})')
	}
}

fn check_desktop_health_receipt(boot_id string, state string, status int) ! {
	challenge := 'a'.repeat(64)
	mut probe := os.new_process('/usr/bin/vinix-session')
	defer { probe.close() }
	probe.set_args(['--desktop-health-receipt', challenge])
	probe.set_redirect_stdio_merged()
	probe.run()
	output := probe.stdout_slurp()
	probe.wait()
	receipt := json2.decode[diagnosticlog.DesktopHealthReceipt](output)!
	if probe.code != status || receipt != diagnosticlog.DesktopHealthReceipt{1, challenge, boot_id, state} {
		return error('desktop health receipt expected ${state} (${status}), got ${output.trim_space()} (${probe.code})')
	}
}

fn check_desktop_health() ! {
	home := '/root/services-health'
	os.mkdir(home, mode: 0o700)!
	os.setenv('VINIX_SESSION_RUNTIME', home, true)
	defer { os.unsetenv('VINIX_SESSION_RUNTIME') }
	boot_id := diagnosticlog.current_boot_id()!
	desktop_health_command('unavailable', 1)!
	check_desktop_health_receipt(boot_id, 'unavailable', 1)!
	assert !os.exists(home + '/vinix-session.0')
	broker := sessionipc.session_start_broker(home) or { return error('cannot start the health fixture broker') }
	wait_ready()
	desktop_health_command('starting', 1)!
	check_desktop_health_receipt(boot_id, 'starting', 1)!
	assert sessionipc.session_call('take', [])! == 'empty'
	desktop_health_command('responsive', 0)!
	check_desktop_health_receipt(boot_id, 'responsive', 0)!
	time.sleep(5200 * time.millisecond)
	assert sessionipc.session_call_ok('ping', [])
	desktop_health_command('stalled', 1)!
	check_desktop_health_receipt(boot_id, 'stalled', 1)!
	assert sessionipc.session_call('take', [])! == 'empty'
	desktop_health_command('responsive', 0)!
	check_desktop_health_receipt(boot_id, 'responsive', 0)!
	assert sessionipc.session_call_ok('shutdown', [])
	mut status := 0
	assert C.waitpid(broker, &status, 0) == broker && status == 0
	sessionipc.session_close_control()
	desktop_health_command('unavailable', 1)!
	check_desktop_health_receipt(boot_id, 'unavailable', 1)!
	println('SERVICE CHECK: desktop health starting, responsive, stalled, recovered and unavailable PASS')
	println('SERVICE CHECK: boot-bound desktop health receipts PASS')
}

fn check_failed_spawn_journal() ! {
	home := '/root/services-restarts'
	os.mkdir(home, mode: 0o700)!
	os.setenv('VINIX_SESSION_RUNTIME', home, true)
	mut config := sessioncore.Supervisor{count: 1}
	config.services[0] = sessioncore.Service{
		name: sessioncore.text('restart-probe')!
		executable: sessioncore.text('/usr/bin/vinix-timesync')!
		restart: .on_failure
		restart_limit: 2
		restart_delay_ms: 100
	}
	config.validate()!
	sessioncore.save(home + '/.vinix-services', config.encode())!
	// A non-directory at the private log path makes the broker's real
	// service launcher fail before it creates a guardian.
	obstruction := home + '/.vinix-service-logs'
	os.write_file(obstruction, 'fixture')!
	broker := sessionipc.session_start_broker(home) or { return error('cannot launch retry fixture') }
	wait_ready()
	wait_restart_limit()
	assert sessionipc.session_call_ok('shutdown', [])
	mut status := 0
	assert C.waitpid(broker, &status, 0) == broker && status == 0
	sessionipc.session_close_control()

	journal := diagnosticlog.session(home)!
	mut seen := [1]int{}
	journal.scan(fn [mut seen] (event diagnosticlog.Event) {
		kind := [
			diagnosticlog.Kind.service_start_failed, .service_restart_scheduled, .service_start_failed,
			.service_restart_scheduled, .service_start_failed, .service_restart_exhausted,
		]!
		values := [0, 100, 0, 200, 0, 3]!
		at := seen[0]
		assert at < kind.len && event.kind == kind[at] && event.value == values[at]
		assert event.component == 'restart-probe' && event.pid == 0
		seen[0]++
	})!
	assert seen[0] == 6
	summary := journal.summary()!
	assert summary.events == [
		diagnosticlog.Count{.service_start_failed, 3},
		diagnosticlog.Count{.service_restart_scheduled, 2},
		diagnosticlog.Count{.service_restart_exhausted, 1},
	]
	assert !json2.encode(summary).contains('restart-probe')
	assert os.read_file(obstruction)! == 'fixture'
	println('SERVICE CHECK: three failed spawns, 100/200 ms backoff, exhausted budget and private export PASS')
}

fn check_log_command(name string, lines string, code int, expected string) ! {
	mut command := os.new_process('/usr/bin/vinix-admin')
	defer { command.close() }
	command.set_args(['services', 'logs', name, lines])
	command.set_redirect_stdio()
	command.run()
	output := command.stdout_slurp()
	command.wait()
	if command.code != code || output != expected {
		return error('service logs got status ${command.code} and ${output.len} bytes: ${command.stderr_slurp()}')
	}
}

fn exercise_ordinary_logs(home string) ! {
	os.setenv('VINIX_SESSION_RUNTIME', home, true)
	// The broker's profile is authoritative even with a different client HOME.
	os.setenv('HOME', '/tmp', true)
	check_log_command('log-probe', '2', 1, '')!
	assert !os.exists(home + '/vinix-session.1000')
	mut config := sessioncore.Supervisor{count: 1}
	config.services[0] = sessioncore.Service{
		name:           sessioncore.text('log-probe')!
		executable:     sessioncore.text('/sbin/init')!
		argument_count: 1
	}
	config.services[0].arguments[0].set('--emit-service-log')!
	config.validate()!
	sessioncore.save(home + '/.vinix-services', config.encode())!
	broker := sessionipc.session_start_broker(home) or { return error('cannot start service log fixture broker') }
	wait_ready()
	mut finished := false
	for _ in 0 .. 100 {
		reply := sessionipc.session_call('service.status', [])!
		if reply.contains('log-probe\tfailed\t1\t1\t0') {
			finished = true
			break
		}
		time.sleep(50 * time.millisecond)
	}
	assert finished
	check_log_command('log-probe', '2', 0, 'second\\x1b[2J\nlast')
	check_log_command('log-probe', '201', 2, '')!
	check_log_command('../log-probe', '2', 1, '')!
	path := home + '/.vinix-service-logs/log-probe.log'
	os.chmod(path, 0o640)!
	check_log_command('log-probe', '2', 1, '')!
	os.chmod(path, 0o600)!
	assert sessionipc.session_call_ok('service.enable', ['0', '0'])
	assert sessionipc.session_call_ok('service.remove', ['log-probe'])
	assert os.read_file(path)! == 'first\nsecond\x1b[2J\nlast'
	check_log_command('log-probe', '2', 1, '')!
	assert sessionipc.session_call_ok('shutdown', [])
	mut status := 0
	assert C.waitpid(broker, &status, 0) == broker && status == 0
	sessionipc.session_close_control()
}

fn check_service_logs() ! {
	home := '/tmp/service-log-probe'
	os.mkdir(home, mode: 0o700)!
	os.chown(home, 1000, 1000)!
	child := C.fork()
	assert child >= 0
	if child == 0 {
		assert C.setgid(1000) == 0 && C.setuid(1000) == 0
		exercise_ordinary_logs(home) or {
			eprintln(err)
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := 0
	assert C.waitpid(child, &status, 0) == child && status == 0
	println('SERVICE CHECK: ordinary private service log tail and refusal PASS')
}

fn main() {
	if os.args.len == 2 && os.args[1] == '--emit-service-log' {
		print('first\nsecond\x1b[2J\nlast')
		return
	}
	$if amd64 {
		serial := C.open(c'/dev/com1', C.O_WRONLY, 0)
		assert serial >= 0
		assert C.dup2(serial, 1) == 1 && C.dup2(serial, 2) == 2
		if serial > 2 { C.close(serial) }
	}
	println('HWTEST START session-services')
	println('SERVICE CHECK: guest init started')
	for path in ['/run', '/root/services-smoke', '/tmp'] { os.mkdir_all(path)! }
	for legacy in [false, true] {
		if legacy && !os.is_executable('/usr/bin/vinix-desktop') { break }
		program := if legacy { '/usr/bin/vinix-desktop' } else { '/usr/bin/vinix-session' }
		broker := sessionipc.session_start_broker_at('/root/services-smoke', program) or { panic('cannot launch broker') }
		wait_ready()
		wait_identity(broker, 'vinix-session')
		assert sessionipc.session_call_ok('attach', [])
		runner := clock_runner()
		wait_identity(runner, 'vinix-service-runner')
		clock := clock_child(runner)
		wait_identity(clock, 'vinix-timesync')
		println('SERVICE CHECK: independent session, runner and timesync identities PASS (legacy=${legacy})')
		assert sessionipc.session_call_ok('shutdown', [])
		mut status := 0
		assert C.waitpid(broker, &status, 0) == broker && status == 0
		sessionipc.session_close_control()
		wait_gone([runner, clock])
		println('SERVICE CHECK: graceful shutdown retires runner and clock PASS')
	}
	broker := sessionipc.session_start_broker('/root/services-smoke') or { panic('cannot launch broker') }
	wait_ready()
	runner := clock_runner()
	clock := clock_child(runner)
	C.kill(broker, C.SIGKILL)
	mut status := 0
	assert C.waitpid(broker, &status, 0) == broker
	sessionipc.session_close_control()
	wait_gone([runner, clock])
	println('SERVICE CHECK: broker crash closes the lease and retires the group PASS')
	check_desktop_health()!
	check_failed_spawn_journal()!
	check_service_logs()!
	println('SESSION SERVICES PASS')
	println('HWTEST PASS session-services')
	for { time.sleep(time.second) }
}
