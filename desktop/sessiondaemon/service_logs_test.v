// SPDX-License-Identifier: GPL-2.0-or-later
module sessiondaemon

import desktop.sessioncore
import desktop.sessionipc
import os
import rand

fn log_test_home() !string {
	tmp := os.join_path(os.temp_dir(), 'vinix-tail-' + rand.uuid_v4())
	os.mkdir(tmp, mode: 0o700)!
	os.mkdir(os.join_path(tmp, '.vinix-service-logs'), mode: 0o700)!
	return tmp
}

fn test_service_log_line_tail_control_escapes_and_bounded_reads() ! {
	home := log_test_home()!
	defer { os.rmdir_all(home) or {} }
	path := os.join_path(home, '.vinix-service-logs', 'clock-sync.log')
	os.write_file(path, 'first\nsecond\x1b[2J\nlast\xff\x00')!
	os.chmod(path, 0o600)!
	data := service_log_tail(home, 'clock-sync', 2)!
	defer { unsafe { data.free() } }
	assert data == sessioncore.service_log_header + 'second\\x1b[2J\nlast\\xff\\x00'
	os.write_file(path, 'first\n\n')!
	blank := service_log_tail(home, 'clock-sync', 1)!
	defer { unsafe { blank.free() } }
	assert blank == sessioncore.service_log_header + '\n'

	large := 'x'.repeat(sessioncore.service_log_bytes + 1000)
	defer { unsafe { large.free() } }
	os.write_file(path, large)!
	capped := service_log_tail(home, 'clock-sync', 1)!
	defer { unsafe { capped.free() } }
	assert capped.starts_with(sessioncore.service_log_header + sessioncore.service_log_omitted)
	assert capped.len == sessioncore.service_log_header.len + sessioncore.service_log_omitted.len
		+ sessioncore.service_log_bytes
	os.write_file(path, large + '\nretained\n')!
	newest := service_log_tail(home, 'clock-sync', 1)!
	defer { unsafe { newest.free() } }
	assert newest == sessioncore.service_log_header + 'retained\n'
}

fn require_log_refusal(home string, name string) {
	if data := service_log_tail(home, name, 2) {
		unsafe { data.free() }
		assert false, 'unsafe or missing log accepted'
	}
}

fn test_service_log_refuses_links_and_nonprivate_modes() ! {
	home := log_test_home()!
	defer { os.rmdir_all(home) or {} }
	logs := os.join_path(home, '.vinix-service-logs')
	path := os.join_path(logs, 'clock-sync.log')
	private := os.join_path(home, 'private-data')
	os.write_file(private, 'private account data')!
	os.chmod(private, 0o600)!
	require_log_refusal(home, 'clock-sync')
	os.symlink(private, path)!
	require_log_refusal(home, 'clock-sync')
	os.rm(path)!
	assert C.link(&char(private.str), &char(path.str)) == 0
	require_log_refusal(home, 'clock-sync')
	os.rm(path)!
	os.mkdir(path, mode: 0o700)!
	require_log_refusal(home, 'clock-sync')
	os.rmdir(path)!
	os.write_file(path, 'public data')!
	os.chmod(path, 0o640)!
	require_log_refusal(home, 'clock-sync')
	os.chmod(path, 0o600)!
	os.chmod(logs, 0o750)!
	require_log_refusal(home, 'clock-sync')
	os.chmod(logs, 0o700)!
	os.chmod(home, 0o770)!
	require_log_refusal(home, 'clock-sync')
	os.chmod(home, 0o700)!
	renamed := os.join_path(home, 'previous')
	os.rename(logs, renamed)!
	os.symlink(renamed, logs)!
	require_log_refusal(home, 'clock-sync')
}

fn test_service_log_broker_checks_names_limits_and_account_before_reading() ! {
	home := log_test_home()!
	defer { os.rmdir_all(home) or {} }
	path := os.join_path(home, '.vinix-service-logs', 'clock-sync.log')
	os.write_file(path, 'original\n')!
	os.chmod(path, 0o600)!
	mut daemon := &SessionDaemon{home: home}
	defer { unsafe { free(daemon) } }
	daemon.supervisor.count = 1
	daemon.supervisor.services[0].name.set('clock-sync')!
	uid := C.getuid()
	peer := sessionipc.SessionCredentials{pid: C.getpid(), uid: uid}
	request := 'service.logs\t636c6f636b2d73796e63\t31'
	for bad in ['service.logs\t2e2e2f636c6f636b2d73796e63\t31',
		'service.logs\t636c6f636b2d73796e63\t323031', 'service.logs\t636c6f636b2d73796e63']! {
		if data := daemon.handle(peer, bad, false) {
			unsafe { data.free() }
			assert false, 'invalid log request accepted'
		}
	}
	other := sessionipc.SessionCredentials{pid: C.getpid(), uid: uid + 1}
	if data := daemon.handle(other, request, false) {
		unsafe { data.free() }
		assert false, 'other account reached the service logs'
	}
	log := daemon.handle(peer, request, false)!
	defer { unsafe { log.free() } }
	assert log == sessioncore.service_log_header + 'original\n'
	daemon.supervisor.count = 0
	if data := daemon.handle(peer, request, false) {
		unsafe { data.free() }
		assert false, 'removed service log exposed through broker'
	}
}
