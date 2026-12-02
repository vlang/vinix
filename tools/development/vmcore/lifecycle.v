// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module vmcore

import devcore
import json2
import os
import os.filelock
import qmpclient
import sourcecommand
import sync.stdatomic
import time

#include <errno.h>

__global stopping = u64(0)

pub fn request_stop(_signal os.Signal) {
	stdatomic.store_u64(&stopping, 1)
}

fn cancelled() bool {
	return stdatomic.load_u64(&stopping) != 0
}

struct StartContext {
	state string
	guest_agent bool
	serial_console bool
mut:
	agent_guard filelock.FileLock
	ready bool
}

fn monitor_child(pid int, raw voidptr) ! {
	mut context := unsafe { &StartContext(raw) }
	mut monitor := await_vm_start(pid, context, 'qmp.sock', time.sys_mono_now() + u64(30 * time.second))!
	monitor.close()
	context.ready = true
	// Start owns channel replacement until QEMU has initialized its endpoints.
	// Release only this startup lease; run.lock still protects the live VM.
	context.agent_guard.release()
	println('VM started; control it with vinix-vm status|pause|resume|shutdown|stop ${context.state}')
	wait_vm_exit(pid, context.state)!
}

fn await_vm_start(pid int, context &StartContext, socket_name string, deadline u64) !qmpclient.Monitor {
	socket := context.state + '/' + socket_name
	for !sourcecommand.child_exited(pid)! {
		if cancelled() { return error('VM start interrupted') }
		if time.sys_mono_now() >= deadline { return error('QEMU startup deadline expired') }
		if os.exists(socket) {
			mut monitor := qmpclient.connect_checked(socket,
				u64_min(deadline, time.sys_mono_now() + u64(2 * time.second)), cancelled) or {
				if time.sys_mono_now() > deadline { return err }
				time.sleep(20 * time.millisecond)
				continue
			}
			mut connected := false
			defer { if !connected { monitor.close() } }
			monitor.request('query-status', {})!
			if context.guest_agent { owned_channel(context.state + '/agent.sock', 'guest agent channel')! }
			if context.serial_console { owned_channel(context.state + '/serial.sock', 'serial console')! }
			connected = true
			return monitor
		}
		time.sleep(20 * time.millisecond)
	}
	return error('QEMU exited before its monitor was ready')
}

fn wait_vm_exit(pid int, state string) ! {
	for !sourcecommand.child_exited(pid)! {
		if cancelled() {
			control('shutdown', state) or {}
			grace := time.sys_mono_now() + u64(5 * time.second)
			for !sourcecommand.child_exited(pid)! && time.sys_mono_now() < grace {
				time.sleep(20 * time.millisecond)
			}
			if !sourcecommand.child_exited(pid)! { control('stop', state) or {} }
			return
		}
		time.sleep(20 * time.millisecond)
	}
}

fn u64_min(a u64, b u64) u64 {
	return if a < b { a } else { b }
}

pub fn start(path string) !int {
	return start_vm(path, false, none)!
}

pub fn start_install(path string) !int {
	return start_vm(path, true, none)!
}

pub fn start_template(path string, bank string, sha256 string, restart bool) !int {
	return start_vm(path, false, TemplateLaunch{bank: bank, sha256: sha256, restart: restart})!
}

fn start_vm(path string, install bool, template ?TemplateLaunch) !int {
	state, config := load(path)!
	verify_vm_boot_pins(config, state)!
	mut context := StartContext{state: state, guest_agent: config.guest_agent,
		serial_console: config.serial_console,
		agent_guard: guest_lease(state)!}
	// Also releases the lease after spawn failure, cancellation or an invalid
	// startup channel. The monitor clears it on successful startup.
	defer { context.agent_guard.release() }
	staged := if launch := template { launch.prepare(state, config)! } else { '' }
	defer { if staged != '' { os.rm(staged) or {} } }
	mut guard := if launch := template {
		if launch.restart { shutdown_for_template(state)! } else { lease(state)! }
	} else { lease(state)! }
	defer { guard.release() }
	ensure_stopped(state)!
	check_start_snapshot(state)!
	if install {
		if config.installer_iso.path == '' { return error('VM has no configured installer ISO') }
		verify_installer(devcore.Pin{state + '/installer.iso', config.installer_iso.sha256})!
	}
	remove_stale_channels(state)!
	argv := boot_arguments(config, state, install)!
	if launch := template { launch.install(state, staged)! }
	result := sourcecommand.run_logged_owned(argv, vm_environment(config),
		cancelled, state + '/qemu.log', false, state, monitor_child, unsafe { &context }, 2) or {
		if staged != '' && !context.ready {
			restore_working_vars(state) or {
				return error('VM startup failed and prior firmware could not be restored: ${err.msg()}')
			}
		}
		os.write_file(state + '/exit.json', json2.encode({
			'error': err.msg()
		}) + '\n')!
		return err
	}
	record_vm_exit(state, result.status)!
	return result.status
}

fn verify_vm_boot_pins(config Config, state string) ! {
	devcore.verify(config.qemu)!
	devcore.verify(devcore.Pin{state + '/code.fd', config.firmware_code.sha256})!
}

fn vm_environment(config Config) map[string]string {
	mut env := devcore.environment(0)
	if config.jit { env['VINIX_ALLOW_WX'] = '1' }
	return env
}

fn remove_stale_channels(state string) ! {
	// Called only after all endpoints failed the transport liveness check.
	for name in ['qmp.sock', trial_monitor_socket, 'agent.sock', 'serial.sock'] {
		if os.exists(state + '/' + name) { os.rm(state + '/' + name)! }
	}
}

fn record_vm_exit(state string, status int) ! {
	os.write_file(state + '/exit.json', json2.encode({'exit_code': status}) + '\n')!
}

fn check_start_snapshot(state string) ! {
	if os.exists(state + '/snapshot.pending.json') {
		return error('incomplete snapshot operation; recover it before starting')
	}
}

fn owned_channel(path string, label string) ! {
	st := os.lstat(path)!
	if st.get_filetype() != .socket || st.uid != u32(os.getuid()) {
		return error('QEMU ${label} is not a socket owned by this user')
	}
}

// A manager can be killed while QEMU survives. Keep that live monitor usable
// and refuse a replacement even after the dead manager's record lock vanishes.
fn ensure_stopped(state string) ! {
	ensure_channel_stopped(state + '/qmp.sock', 'monitor')!
	ensure_channel_stopped(state + '/' + trial_monitor_socket, 'trial monitor')!
	ensure_channel_stopped(state + '/agent.sock', 'guest agent channel')!
	ensure_channel_stopped(state + '/serial.sock', 'serial console')!
}

fn ensure_channel_stopped(path string, label string) ! {
	st := os.lstat(path) or {
		if err.code() == C.ENOENT { return }
		return err
	}
	if st.get_filetype() != .socket {
		return error('VM ${label} path is not a socket; inspect it before restarting')
	}
	// A failed greeting says nothing about whether the listener is alive.
	// Preserve it even when QEMU is hung or its protocol is unavailable.
	if qmpclient.socket_in_use(path, time.sys_mono_now() + u64(time.second), unsafe { nil })! {
		return error('QEMU is still running or its ${label} is occupied; inspect the existing VM before restarting')
	}
}

pub fn control(action string, path string) !json2.Any {
	state, _ := load(path)!
	command := match action {
		'status' { 'query-status' }
		'pause' { 'stop' }
		'resume' { 'cont' }
		'reset' { 'system_reset' }
		'shutdown' { 'system_powerdown' }
		'stop' { 'quit' }
		else { return error('unknown VM action: ${action}') }
	}
	mut monitor := qmpclient.connect_checked(state + '/qmp.sock',
		time.sys_mono_now() + u64(5 * time.second), unsafe { nil })!
	defer { monitor.close() }
	return monitor.request(command, {})!
}
