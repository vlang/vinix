// SPDX-License-Identifier: GPL-2.0-or-later
module diagnosticlog

import json2
import os

#include <stdlib.h>

fn C.mkdtemp(&char) &char

$if track_heap ? {
	#include "@VMODROOT/tools/tests/heap_tracker.h"
	fn C.vinix_heap_begin()
	fn C.vinix_heap_end() u64
}

fn private_home() !string {
	home := os.join_path(os.temp_dir(), 'vinix-diagnostics-XXXXXX')
	if isnil(C.mkdtemp(&char(home.str))) {
		return error('cannot create diagnostics fixture directory')
	}
	return os.real_path(home)
}

fn test_report_and_export_only_expose_allowlisted_data() {
	home := private_home()!
	defer { os.rmdir_all(home) or {} }
	journal := session(home)!
	assert journal.summary()!.events.len == 0
	crash := process_failure('private-project', 421, 11) or { panic('missing crash') }
	assert crash.kind == .process_crash && crash.value == 11
	failure := process_failure('private-project', 422, 5 << 8) or { panic('missing exit failure') }
	assert failure.kind == .process_failed && failure.value == 5
	assert process_failure('private-project', 423, 0) == none
	journal.append(crash)!
	journal.append(failure)!
	journal.append(crash)!
	journal.append(event(.process_crash, 'password="test-secret"', 421, 11)) or {
		assert err.msg() == 'invalid diagnostics event'
	}
	private := os.read_file(os.join_path(home, '.vinix-diagnostics', active_file))!
	assert private.contains('private-project') && private.contains('421')
	assert !private.contains('test-secret')
	summary := journal.summary()!
	assert summary.events == [Count{.process_crash, 2}, Count{.process_failed, 1}]
	public := json2.encode(summary)
	for sensitive in ['private-project', '421', '422', 'component', 'time', 'value', 'pid'] {
		assert !public.contains(sensitive)
	}
}

fn test_torn_and_invalid_rows_do_not_appear_in_snapshot() {
	home := private_home()!
	defer { os.rmdir_all(home) or {} }
	journal := session(home)!
	record := event(.boot_started, 'init', 0, 0)
	journal.append(record)!
	path := os.join_path(home, '.vinix-diagnostics', active_file)
	mut file := os.open_append(path)!
	file.write_string('{"component":"invalid","pid":0}\n')!
	file.write_string(json_line(record))! // Valid JSON, interrupted before newline.
	file.close()
	assert journal.summary()!.events == [Count{.boot_started, 1}]
	journal.append(event(.desktop_ready, 'desktop', 0, 2))!
	assert journal.summary()!.events == [Count{.boot_started, 1}, Count{.desktop_ready, 1}]
}

fn test_boot_filter_keeps_legacy_rows_available_and_export_private() {
	home := private_home()!
	defer { os.rmdir_all(home) or {} }
	journal := session(home)!
	journal.append(event(.boot_started, 'initial', 0, 0))!
	current := '00112233-4455-4677-8899-aabbccddeeff'
	older := 'fedcba98-7654-4321-a234-56789abcdef0'
	path := os.join_path(home, '.vinix-diagnostics', active_file)
	legacy := event(.desktop_timeout, 'legacy', 0, 45)
	prior := Event{ ...event(.process_failed, 'private-previous', 211, 7), boot_id: older }
	live := Event{ ...event(.desktop_ready, 'private-current', 311, 1), boot_id: current }
	os.write_file(path, '${json_line(prior)}\n${json_line(legacy)}\n${json_line(live)}\n')!
	assert live.boot_id == json2.decode[Event](json_line(live))!.boot_id
	assert json2.decode[Event](json_line(legacy))!.boot_id == ''
	assert journal.summary()!.events == [Count{.desktop_ready, 1}, Count{.desktop_timeout, 1},
		Count{.process_failed, 1}]
	filtered := journal.summary(boot_id: current)!
	assert filtered.events == [Count{.desktop_ready, 1}]
	assert !json2.encode(filtered).contains(current) && !json2.encode(filtered).contains('boot_id')
	assert journal.summary(boot_id: older)!.events == [Count{.process_failed, 1}]
	if _ := journal.summary(boot_id: 'forged') { assert false }
	assert json_line(Event{ ...live, boot_id: 'forged' }) == ''
}

fn test_rotation_keeps_only_current_and_previous_files() {
	home := private_home()!
	defer { os.rmdir_all(home) or {} }
	journal := session(home)!
	journal.append(event(.boot_started, 'initial', 0, 0))!
	dir := os.join_path(home, '.vinix-diagnostics')
	active := os.join_path(dir, active_file)
	previous := os.join_path(dir, previous_file)
	for index in 0 .. 2 {
		// Force both rotation edges without thousands of test-only sync calls.
		fd := C.open(&char(active.str), C.O_RDWR | C.O_CLOEXEC, 0)
		assert fd >= 0
		assert C.ftruncate(fd, journal_limit - 2) == 0
		assert C.close(fd) == 0
		journal.append(event(.desktop_timeout, 'desktop', 0, index))!
		assert os.file_size(active) < record_limit
		assert os.file_size(previous) == journal_limit - 2
	}
	mut contents := os.ls(dir)!
	contents.sort()
	assert contents == [active_file, previous_file, 'lock']
	retained := journal.summary()!.events
	assert retained == [Count{.desktop_timeout, 2}], '${retained}'
}

fn test_journal_refuses_symlink_hard_link_and_world_readable_file() {
	home := private_home()!
	defer { os.rmdir_all(home) or {} }
	out := os.join_path(home, 'unrelated')
	os.write_file(out, 'keep me')!
	os.chmod(out, 0o600)!
	journal := session(home)!
	private := os.join_path(home, '.vinix-diagnostics')
	os.symlink(home, private)!
	record := event(.boot_started, 'init', 0, 0)
	if _ := journal.append(record) {
		assert false
	}
	os.rm(private)!
	journal.append(record)!
	path := os.join_path(private, active_file)
	os.rm(path)!
	os.symlink(out, path)!
	if _ := journal.append(record) {
		assert false
	}
	if _ := journal.summary() {
		assert false
	}
	os.rm(path)!
	os.link(out, path)!
	if _ := journal.append(record) {
		assert false
	}
	assert os.read_file(out)! == 'keep me'
	os.rm(path)!
	journal.append(record)!
	os.chmod(path, 0o644)!
	if _ := journal.append(record) {
		assert false
	}
	if _ := journal.summary() {
		assert false
	}
}

fn test_repeated_supervisor_reports_release_allocations() {
	$if track_heap ? {
		home := private_home()!
		defer { os.rmdir_all(home) or {} }
		journal := session(home)!
		journal.append(event(.service_started, 'boot', 1, 0))!
		C.vinix_heap_begin()
		for _ in 0 .. 100 {
			journal.append(event(.service_exited, 'long-running-service', 2100, 256))!
		}
		assert C.vinix_heap_end() == 0
	}
}
