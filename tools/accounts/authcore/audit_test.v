// SPDX-License-Identifier: GPL-2.0-or-later
module authcore

import os

fn audit_fixture(label string) !string {
	dir := os.join_path(os.temp_dir(), 'vinix-auth-audit-${os.getpid()}-${label}')
	os.mkdir(dir, mode: 0o700)!
	return dir
}

fn write_audit_batch(path string, worker int) bool {
	padding := 'x'.repeat(350)
	for row in 0 .. 100 {
		append_audit(path, '${worker}/${row} ${padding}\n') or {
			eprintln('writer ${worker}, record ${row}: ${err}')
			return false
		}
	}
	return true
}

fn test_audit_serializes_append_and_rotation() ! {
	dir := audit_fixture('concurrent')!
	defer { os.rmdir_all(dir) or {} }
	path := os.join_path(dir, 'auth.log')
	writers := [spawn write_audit_batch(path, 0), spawn write_audit_batch(path, 1),
		spawn write_audit_batch(path, 2), spawn write_audit_batch(path, 3),
		spawn write_audit_batch(path, 4), spawn write_audit_batch(path, 5),
		spawn write_audit_batch(path, 6), spawn write_audit_batch(path, 7)]
	mut complete := true
	for writer in writers {
		if !writer.wait() { complete = false }
	}
	assert complete
	previous := path + '.1'
	mut records := map[string]bool{}
	for slot in [previous, path] {
		info := os.stat(slot)!
		assert info.size <= audit_limit
		assert info.mode & 0o777 == 0o600
		text := os.read_file(slot)!
		assert text.ends_with('\n')
		for record in text.split_into_lines() {
			assert record.all_after_first(' ') == 'x'.repeat(350)
			id := record.all_before(' ')
			assert id !in records
			records[id] = true
		}
	}
	assert records.len == 800
	for worker in 0 .. 8 {
		for row in 0 .. 100 {
			assert '${worker}/${row}' in records
		}
	}
}

fn test_audit_retains_complete_legacy_lines() ! {
	dir := audit_fixture('legacy')!
	defer { os.rmdir_all(dir) or {} }
	path := os.join_path(dir, 'auth.log')
	recent := 'recent complete record\n'
	os.write_file(path, 'x'.repeat(audit_limit) + '\n' + recent + 'partial record')!
	os.chmod(path, 0o600)!
	os.write_file(path + '.1.rotate', 'partial earlier rotation')!
	os.chmod(path + '.1.rotate', 0o600)!
	append_audit(path, 'new record\n')!
	assert os.read_file(path)! == 'new record\n'
	assert os.read_file(path + '.1')! == recent
	assert !os.exists(path + '.1.rotate')
	os.write_file(path, 'interrupted record')!
	append_audit(path, 'after interruption\n')!
	assert os.read_file(path)! == 'interrupted record [interrupted]\nafter interruption\n'
}

fn test_audit_requires_a_private_lock_directory() ! {
	dir := audit_fixture('public-directory')!
	defer { os.rmdir_all(dir) or {} }
	os.chmod(dir, 0o755)!
	path := os.join_path(dir, 'auth.log')
	append_audit(path, 'entry\n') or {
		assert !os.exists(path)
		return
	}
	assert false, 'accepted a publicly accessible audit directory'
}

fn test_audit_refuses_links_and_preserves_kernel_reporting() ! {
	dir := audit_fixture('links')!
	defer { os.rmdir_all(dir) or {} }
	path := os.join_path(dir, 'auth.log')
	victim := os.join_path(dir, 'existing')
	events := os.join_path(dir, 'events')
	os.write_file(victim, 'original\n')!
	os.chmod(victim, 0o600)!
	os.write_file(events, '')!
	os.symlink(victim, path)!
	env := Env{ log: path, events: events }
	env.record(Peer{ pid: 10, uid: 1000 }, 'action\nsecondary', 'denied: text\nsecondary')
	assert os.read_file(events)! == '10 1 auth:action?secondary:denied'
	assert os.read_file(victim)! == 'original\n'
	os.rm(path)!
	os.link(victim, path)!
	append_audit(path, 'bad\n') or {
		assert os.read_file(victim)! == 'original\n'
		os.rm(path)!
		env.record(Peer{ pid: 10, uid: 1000 }, 'action\nsecondary', 'denied: text\nsecondary')
		assert os.read_file(path)!.ends_with(' action?secondary: denied: text?secondary\n')
		return
	}
	assert false, 'accepted a hard-linked log'
}
