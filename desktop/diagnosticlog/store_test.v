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
	assert journal.summary(kind: .process_failed)!.events == [Count{.process_failed, 1}]
	assert journal.summary(component: 'legacy')!.events == [Count{.desktop_timeout, 1}]
	assert journal.summary(boot_id: current, component: 'private-current', kind: .desktop_ready)!.events == filtered.events
	assert journal.summary(component: 'private-current', kind: .process_failed)!.events.len == 0
	assert journal.summary(boot_id: older, component: 'private-current')!.events.len == 0
	if _ := journal.summary(boot_id: 'forged') { assert false }
	if _ := journal.summary(component: 'private/current') { assert false }
	assert json_line(Event{ ...live, boot_id: 'forged' }) == ''
}

fn test_boot_inventory_groups_retained_records_and_counts_untagged_rows() ! {
	home := private_home()!
	defer { os.rmdir_all(home) or {} }
	journal := session(home)!
	empty := journal.boot_inventory()!
	defer { empty.release() }
	assert empty.boots.len == 0 && empty.untagged_records == 0
	base := event(.process_failed, 'private-project', 1234, 7)
	journal.append(base)!
	older := 'fedcba98-7654-4321-a234-56789abcdef0'
	newer := '00112233-4455-4677-8899-aabbccddeeff'
	previous := '${home}/.vinix-diagnostics/${previous_file}'
	active := '${home}/.vinix-diagnostics/${active_file}'
	old_line := json_line(Event{...base, boot_id: older, uptime_ms: 900})
	new_line := json_line(Event{
		...event(.desktop_ready, 'another-project', 4321, 0)
		boot_id: newer
		uptime_ms: 10
	})
	untagged := json_line(base)
	os.write_file(previous, '${old_line}\n${untagged}\n${new_line}\n')!
	os.chmod(previous, 0o600)!
	os.write_file(active, '${new_line}\n{"boot_id":"bogus"}\n${old_line}\n${new_line}')!
	inventory := journal.boot_inventory()!
	defer { inventory.release() }
	assert json2.encode(inventory) == '{"version":1,"boots":[{"boot_id":"${older}","records":2},{"boot_id":"${newer}","records":2}],"untagged_records":1}'
	by_kind := journal.boot_inventory(kind: .process_failed)!
	defer { by_kind.release() }
	assert by_kind.boots == [BootCount{older, 2}]
	assert by_kind.untagged_records == 1
	by_component := journal.boot_inventory(component: 'another-project')!
	defer { by_component.release() }
	assert by_component.boots == [BootCount{newer, 2}]
	assert by_component.untagged_records == 0
	combined := journal.boot_inventory(kind: .desktop_ready, component: 'another-project')!
	defer { combined.release() }
	assert combined.boots == by_component.boots && combined.untagged_records == 0
	no_match := journal.boot_inventory(kind: .process_failed, component: 'another-project')!
	defer { no_match.release() }
	assert no_match.boots.len == 0 && no_match.untagged_records == 0
}

fn test_uptime_bounds_are_inclusive_and_boot_scoped() ! {
	home := private_home()!
	defer { os.rmdir_all(home) or {} }
	journal := session(home)!
	journal.append(event(.boot_started, 'init', 0, 0))!
	boot := '00112233-4455-4677-8899-aabbccddeeff'
	older := 'fedcba98-7654-4321-a234-56789abcdef0'
	path := os.join_path(home, '.vinix-diagnostics', active_file)
	base := event(.service_started, 'private-unit', 711, 0)
	mut records := []string{}
	for uptime in [i64(0), 19, 20, 30, 31, max_i64]! {
		records << json_line(Event{ ...base, boot_id: boot, uptime_ms: uptime })
	}
	records << json_line(Event{ ...base, boot_id: older, uptime_ms: 20 })
	records << json_line(Event{ ...base, uptime_ms: 20 })
	os.write_file(path, records.join('\n') + '\n')!
	assert journal.summary(boot_id: boot, uptime_from_ms: 20, uptime_to_ms: 30)!.events == [Count{.service_started, 2}]
	assert journal.summary(boot_id: boot, uptime_to_ms: 0)!.events == [Count{.service_started, 1}]
	assert journal.summary(boot_id: boot, uptime_from_ms: max_i64)!.events == [Count{.service_started, 1}]
	assert journal.summary(boot_id: boot, uptime_from_ms: 21, uptime_to_ms: 29)!.events.len == 0
	for options in [ScanOptions{uptime_from_ms: 0}, ScanOptions{boot_id: boot, uptime_to_ms: -1},
		ScanOptions{boot_id: boot, uptime_from_ms: -1}, ScanOptions{boot_id: boot, uptime_from_ms: 30, uptime_to_ms: 20}] {
		if _ := journal.summary(options) { assert false, 'accepted invalid uptime bounds' }
	}
}

struct TailPids {
mut:
	values []int
}

fn test_tail_selects_matching_records_across_both_files_in_retention_order() ! {
	home := private_home()!
	defer { os.rmdir_all(home) or {} }
	journal := session(home)!
	mut pids := &TailPids{}
	visit := fn [mut pids] (e Event) {
		pids.values << e.pid
	}
	journal.tail(max_tail_records, visit)!
	assert pids.values.len == 0
	assert journal.summary_recent(max_tail_records)!.events.len == 0
	for count in [0, -1, max_tail_records + 1] {
		if _ := journal.tail(count, visit) { assert false, 'accepted invalid tail count' }
		if _ := journal.summary_recent(count) { assert false, 'accepted invalid recent export count' }
	}

	journal.append(event(.boot_started, 'init', 0, 0))!
	dir := os.join_path(home, '.vinix-diagnostics')
	previous := os.join_path(dir, previous_file)
	active := os.join_path(dir, active_file)
	boot := '00112233-4455-4677-8899-aabbccddeeff'
	base := Event{ ...event(.service_started, 'private-unit', 90, 0), boot_id: boot, uptime_ms: 500 }
	first := Event{ ...base, pid: 31, uptime_ms: 250 }
	second := Event{ ...base, pid: 86, uptime_ms: 200 }
	other_boot := Event{ ...second, pid: 77, boot_id: 'fedcba98-7654-4321-a234-56789abcdef0' }
	latest := Event{ ...base, pid: 5, uptime_ms: 300 }
	other_component := Event{ ...latest, component: 'other-unit' }
	other_kind := Event{ ...latest, kind: .service_exited }
	os.write_file(previous, '${json_line(base)}\n${json_line(first)}\n${json_line(second)}\n${json_line(other_boot)}\n')!
	os.chmod(previous, 0o600)!
	os.write_file(active, '${json_line(latest)}\n${json_line(other_component)}\n${json_line(other_kind)}\n{}\n${json_line(first)}')!

	options := ScanOptions{ boot_id: boot, component: base.component, kind: base.kind,
		uptime_from_ms: 200, uptime_to_ms: 300 }
	journal.tail(2, visit, options)!
	assert pids.values == [86, 5]
	pids.values.clear()
	journal.tail(1, visit, options)!
	assert pids.values == [5]
	pids.values.clear()
	journal.tail(max_tail_records, visit, options)!
	assert pids.values == [31, 86, 5]
	mixed := journal.summary_recent(3, ScanOptions{ ...options, kind: none })!
	assert json2.encode(mixed) == '{"version":1,"events":[{"kind":"service_started","count":2},{"kind":"service_exited","count":1}]}'
	assert journal.summary_recent(2, options)!.events == [Count{.service_started, 2}]
	assert journal.summary_recent(max_tail_records, options)!.events == [Count{.service_started, 3}]
}

fn fill_for_rotation(active string) {
	// Force the rotation edge without thousands of test-only sync calls.
	fd := C.open(&char(active.str), C.O_RDWR | C.O_CLOEXEC, 0)
	assert fd >= 0
	assert C.ftruncate(fd, journal_limit - 2) == 0
	assert C.close(fd) == 0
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
		fill_for_rotation(active)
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

struct FollowEvents {
mut:
	components []string
}

fn test_follow_drains_rotation_in_order_and_detects_a_retention_gap() {
	home := private_home()!
	defer { os.rmdir_all(home) or {} }
	journal := session(home)!
	mut cursor := FollowCursor{}
	defer { cursor.file.close() }
	mut seen := &FollowEvents{}
	visit := fn [mut seen] (e Event) {
		seen.components << e.component.clone()
	}
	active := os.join_path(home, '.vinix-diagnostics', active_file)
	journal.append(event(.boot_started, 'preexisting', 0, 0))!
	mut file := os.open_append(active)!
	file.write_string(json_line(event(.boot_started, 'old-interrupted', 0, 0)))!
	file.close()
	journal.follow_sample(mut cursor, .skip_retained, visit, kind: .desktop_ready)!
	journal.append(event(.desktop_ready, 'new-before-rotate', 0, 0))!
	journal.append(event(.process_failed, 'unselected-event', 0, 0))!
	dir := journal.open_directory(false)!
	held := journal.lock(dir, true)!
	mut busy := false
	journal.follow_sample(mut cursor, .next, visit, kind: .desktop_ready) or {
		busy = err.code() == journal_busy_code
		unsafe { err.free() }
	}
	held.close()
	C.close(dir)
	assert busy && seen.components.len == 0
	fill_for_rotation(active)
	journal.append(event(.desktop_ready, 'new-after-rotate', 0, 0))!
	journal.follow_sample(mut cursor, .next, visit, kind: .desktop_ready)!
	journal.follow_sample(mut cursor, .next, visit, kind: .desktop_ready)!
	assert seen.components == ['new-before-rotate', 'new-after-rotate']

	for _ in 0 .. 2 {
		fill_for_rotation(active)
		journal.append(event(.desktop_ready, 'missed-rotation', 0, 0))!
	}
	journal.follow_sample(mut cursor, .next, visit, kind: .desktop_ready) or {
		assert err.msg() == 'diagnostics journal rotated past the follow cursor'
		return
	}
	assert false
}

fn test_follow_from_empty_ignores_torn_rows_and_other_boots() {
	home := private_home()!
	defer { os.rmdir_all(home) or {} }
	journal := session(home)!
	mut cursor := FollowCursor{}
	defer { cursor.file.close() }
	mut seen := &FollowEvents{}
	visit := fn [mut seen] (e Event) {
		seen.components << e.component.clone()
	}
	boot := '00112233-4455-4677-8899-aabbccddeeff'
	journal.follow_sample(mut cursor, .skip_retained, visit, boot_id: boot)!
	journal.follow_sample(mut cursor, .next, visit, boot_id: boot)!
	journal.append(event(.boot_started, 'overwritten-fixture', 0, 0))!
	active := os.join_path(home, '.vinix-diagnostics', active_file)
	event := event(.boot_started, 'first-record', 0, 0)
	prior := Event{ ...event, component: 'older-boot', boot_id: 'fedcba98-7654-4321-a234-56789abcdef0' }
	live := Event{ ...event, boot_id: boot }
	torn := Event{ ...live, component: 'interrupted' }
	legacy_kind := json_line(live).replace('"boot_started"', '0')
	os.write_file(active, '${json_line(prior)}\n${legacy_kind}\n${json_line(torn)}')!
	journal.follow_sample(mut cursor, .next, visit, boot_id: boot)!
	journal.follow_sample(mut cursor, .next, visit, boot_id: boot)!
	mut file := os.open_append(active)!
	file.write_string('!\n${json_line(Event{ ...live, component: 'next-record' })}\n')!
	file.close()
	journal.follow_sample(mut cursor, .next, visit, boot_id: boot)!
	assert seen.components == ['first-record', 'next-record']
}

fn test_follow_replays_both_files_then_reads_live_appends_once_across_rotation() ! {
	home := private_home()!
	defer { os.rmdir_all(home) or {} }
	journal := session(home)!
	active := os.join_path(home, '.vinix-diagnostics', active_file)
	retained := event(.service_started, 'previous', 0, 0)
	journal.append(retained)!
	fill_for_rotation(active)
	journal.append(Event{...retained, component: 'active'})!
	journal.append(Event{...retained, component: 'different-kind', kind: .service_exited})!
	mut file := os.open_append(active)!
	file.write_string(json_line(Event{...retained, component: 'torn-record'}))!
	file.close()
	mut cursor := FollowCursor{}
	defer { cursor.file.close() }
	mut seen := &FollowEvents{}
	visit := fn [mut seen, journal, retained] (e Event) {
		seen.components << e.component.clone()
		if e.component == 'previous' {
			journal.append(Event{...retained, component: 'during-replay'}) or { panic(err) }
		}
	}
	journal.follow_sample(mut cursor, .read_retained, visit, kind: .service_started)!
	assert seen.components == ['previous', 'active']
	fill_for_rotation(active)
	journal.append(Event{...retained, component: 'after-rotation'})!
	journal.follow_sample(mut cursor, .next, visit, kind: .service_started)!
	journal.follow_sample(mut cursor, .next, visit, kind: .service_started)!
	assert seen.components == ['previous', 'active', 'during-replay', 'after-rotation']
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

fn test_repeated_follow_samples_release_record_buffers() {
	$if track_heap ? {
		home := private_home()!
		defer { os.rmdir_all(home) or {} }
		journal := session(home)!
		mut cursor := FollowCursor{}
		defer { cursor.file.close() }
		ignore_event := fn (_ Event) {}
		journal.append(event(.service_started, 'boot', 1, 0))!
		journal.follow_sample(mut cursor, .skip_retained, ignore_event, kind: .service_exited)!
		C.vinix_heap_begin()
		for _ in 0 .. 100 {
			journal.append(event(.service_exited, 'long-running-service', 2100, 256))!
			journal.follow_sample(mut cursor, .next, ignore_event, kind: .service_exited)!
		}
		// json2 uses a one-byte EOF marker in each of the two JSON parses.
		assert C.vinix_heap_end() <= 2 * 100
	}
}

fn test_repeated_tail_releases_selected_records() {
	$if track_heap ? {
		home := private_home()!
		defer { os.rmdir_all(home) or {} }
		journal := session(home)!
		for pid in 1 .. 4 {
			journal.append(event(.service_started, 'private-service', pid, 0))!
		}
		ignore_event := fn (_ Event) {}
		journal.tail(2, ignore_event)!
		C.vinix_heap_begin()
		for _ in 0 .. 100 {
			journal.tail(2, ignore_event)!
		}
		// The two JSON parses already retain one EOF byte each per record.
		retained := C.vinix_heap_end()
		assert retained <= 6 * 100, 'tail retained ${retained} bytes'
		C.vinix_heap_begin()
		for _ in 0 .. 100 {
			summary := journal.summary_recent(2)!
			assert summary.events.len == 1 && summary.events[0].count == 2
			unsafe { summary.events.free() }
		}
		exported := C.vinix_heap_end()
		assert exported <= retained, 'recent export retained ${exported} bytes, tail retained ${retained}'
	}
}

fn test_repeated_boot_inventory_releases_indexes_and_identifiers() {
	$if track_heap ? {
		home := private_home()!
		defer { os.rmdir_all(home) or {} }
		journal := session(home)!
		base := event(.service_started, 'private-service', 1122, 0)
		journal.append(base)!
		active := '${home}/.vinix-diagnostics/${active_file}'
		mut file := os.create(active)!
		for index in 0 .. 24 {
			id := '${index:08x}-2345-4567-8910-a1b2c3d4e5f6'
			line := json_line(Event{...base, boot_id: id})
			file.write_string('${line}\n${line}\n')!
		}
		file.close()
		ignore_event := fn (_ Event) {}
		C.vinix_heap_begin()
		for _ in 0 .. 100 {
			journal.scan(ignore_event)!
		}
		parser_bytes := C.vinix_heap_end()
		C.vinix_heap_begin()
		for _ in 0 .. 100 {
			inventory := journal.boot_inventory()!
			assert inventory.boots.len == 24 && inventory.boots[23].records == 2
			inventory.release()
		}
		// The same tagged rows are decoded by the baseline scan.
		retained := C.vinix_heap_end()
		assert retained <= parser_bytes, 'boot inventory retained ${retained} bytes, scan retained ${parser_bytes}'
	}
}
