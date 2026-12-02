// SPDX-License-Identifier: GPL-2.0-or-later
module vmcore

import crypto.rand
import os
import os.filelock
import qmpclient
import time
import tools.ovmfboot

struct TemplateLaunch {
	bank string
	sha256 string
	restart bool
}

fn (launch TemplateLaunch) prepare(state string, config Config) !string {
	if config.architecture != 'x86_64' { return error('OVMF template launch requires x86_64') }
	check_start_snapshot(state)!
	check_working_vars(state + '/vars.fd', false)!
	check_working_vars(state + '/vars.previous.fd', true)!
	staged := state + '/.vars-launch-' + rand.bytes(16)!.hex()
	ovmfboot.prepare_template(launch.bank, launch.sha256, staged)!
	return staged
}

fn (launch TemplateLaunch) install(state string, staged string) ! {
	if cancelled() { return error('template launch interrupted') }
	if ovmfboot.selected_template(launch.bank)!.sha256 != launch.sha256 {
		return error('firmware template selection changed before launch')
	}
	working := state + '/vars.fd'
	previous := state + '/vars.previous.fd'
	check_working_vars(working, false)!
	check_working_vars(previous, true)!
	backup := staged + '.previous'
	os.link(working, backup)!
	defer { os.rm(backup) or {} }
	os.rename(backup, previous)!
	os.rename(staged, working)!
}

fn check_working_vars(path string, may_be_absent bool) ! {
	info := os.lstat(path) or {
		if may_be_absent && err.code() == C.ENOENT { return }
		return err
	}
	if info.get_filetype() != .regular || info.uid != u32(os.getuid()) {
		return error('expected a regular firmware variables file owned by this user: ${path}')
	}
}

fn restore_working_vars(state string) ! {
	os.rename(state + '/vars.previous.fd', state + '/vars.fd')!
}

// The startup/channel lease excludes competing starts while the prior owner
// drains its child and releases run.lock. Never power off via a PID or use quit.
fn shutdown_for_template(state string) !filelock.FileLock {
	socket := state + '/qmp.sock'
	owned_channel(socket, 'monitor')!
	deadline := time.sys_mono_now() + u64(30 * time.second)
	mut monitor := qmpclient.connect_checked(socket, time.sys_mono_now() + u64(5 * time.second),
		cancelled)!
	defer { monitor.close() }
	monitor.set_deadline(deadline)
	monitor.powerdown()!
	for !cancelled() && time.sys_mono_now() < deadline {
		guard := lease(state) or {
			time.sleep(20 * time.millisecond)
			continue
		}
		return guard
	}
	return error('VM owner did not release the run lease after guest shutdown')
}
