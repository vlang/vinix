// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time

#include <signal.h>

const fixture_ping_client = '/usr/bin/vinix-ping-client'
const fixture_ping_mode = '/home/x11-fixture/client-ping-mode'
const fixture_ping_status = '/home/x11-fixture/client-ping-status'

fn fixture_client_phase(mut app HostedX11App, wanted string) ! {
	end := monotonic_millis() + 20_000
	for monotonic_millis() < end {
		if app.poll_host(x11_fixture_home, monotonic_millis()) {
			return error('EWMH ping fixture exited before ${wanted}')
		}
		if status := os.read_file(fixture_ping_status) {
			matches := status == wanted
			unsafe { status.free() }
			if matches { return }
		}
		time.sleep(20 * time.millisecond)
	}
	return error('real client never reached ${wanted}')
}

fn fixture_ping_poll_until(mut app HostedX11App, end i64) ! {
	for monotonic_millis() < end {
		if app.poll_host(x11_fixture_home, monotonic_millis()) {
			return error('EWMH ping fixture exited during diagnostic polling')
		}
		time.sleep(20 * time.millisecond)
	}
}

fn fixture_client_timeout(mut app HostedX11App, previous int) ! {
	end := monotonic_millis() + 12_000
	for monotonic_millis() < end {
		if app.poll_host(x11_fixture_home, monotonic_millis()) {
			return error('EWMH ping fixture exited before its timeout')
		}
		events := fixture_hosted_events()!
		if events.len > previous {
			last := events.last()
			if events.len != previous + 1 || last.kind != .application_response_timeout
				|| last.component != 'fixture-ping' || last.pid != 0
				|| last.value != hosted_client_ping_deadline_ms {
				return error('the missing EWMH reply was attributed to the wrong component or PID')
			}
			return
		}
		time.sleep(100 * time.millisecond)
	}
	return error('responsive X server and silent participating client produced no timeout')
}

fn fixture_client_ping() ! {
	previous := fixture_hosted_events()!.len
	root := desktop_hosted_x11_root() or { return error('could not prepare X11 private parent') }
	directory := root + '/client-ping-qualification'
	os.write_file(fixture_ping_mode, 'reply')!
	child := desktop_spawn_wine_host(directory, 480, 320, fixture_ping_client, false, false,
		false) or { return error('could not start the real EWMH ping client') }
	mut app := HostedX11App{
		host_pid:             child.pid
		input_fd:             child.input
		host_status_fd:       child.status
		health:               HostedHealth{ fd: child.health, probe_at: monotonic_millis() + hosted_health_announcement_ms }
		diagnostic_component: 'fixture-ping'
		directory:            directory
	}
	defer {
		if app.host_pid > 1 {
			app.close_app()
			_ = desktop_wait_child(child.pid)
		}
		if os.exists(directory + '.log') {
			println('HWTEST INFO ping bridge log: ' + (os.read_file(directory + '.log') or { '' }))
		}
	}
	fixture_client_phase(mut app, '1 echo')!
	if !app.health.client_ping || fixture_hosted_events()!.len != previous {
		return error('negotiation or healthy-client control failed')
	}
	os.write_file(fixture_ping_mode, 'drop')!
	fixture_client_phase(mut app, '2 drop')!
	received_at := monotonic_millis()
	server := fixture_hosted_child(child.pid, 'Xvfb', directory + '/Xauthority') or {
		return error('owned Xvfb child is absent')
	}
	if C.kill(server.pid, C.SIGSTOP) != 0 { return error('could not stop Xvfb during client ping') }
	mut stopped := true
	defer { if stopped { C.kill(server.pid, C.SIGCONT) } }
	fixture_ping_poll_until(mut app, received_at + 1_900)!
	if C.kill(server.pid, C.SIGCONT) != 0 { return error('could not resume Xvfb during client ping') }
	stopped = false
	fixture_ping_poll_until(mut app, received_at + hosted_client_ping_deadline_ms + 600)!
	if fixture_hosted_events()!.len != previous {
		return error('an X server stall was attributed to the client')
	}
	fixture_client_phase(mut app, '3 drop')!
	fixture_client_timeout(mut app, previous)!
	fixture_ping_poll_until(mut app, monotonic_millis() + 1_500)!
	if fixture_hosted_events()!.len != previous + 1 { return error('duplicate client timeout') }
	os.write_file(fixture_ping_mode, 'late')!
	fixture_client_phase(mut app, '3 late')!
	fixture_client_phase(mut app, '4 echo')!
	os.write_file(fixture_ping_mode, 'replace')!
	fixture_client_phase(mut app, '5 replaced')!
	fixture_ping_poll_until(mut app, monotonic_millis() + hosted_client_ping_deadline_ms + 600)!
	if fixture_hosted_events()!.len != previous + 1 {
		return error('a destroyed window or its unsupported replacement produced a timeout')
	}
}
