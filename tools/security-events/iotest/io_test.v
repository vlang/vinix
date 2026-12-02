// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
//
// The collector as a program, against snapshots in a file: what it writes,
// that a second run repeats nothing, that it sets logs aside and deletes by
// the settings, and what it refuses to write into.
module main

import os
import time

const boot = '00112233445566778899aabbccddeeff'

fn snapshot_text(total int, retained int) string {
	mut lines := [
		'version=1 capacity=256 total=${total} retained=${retained} dropped=0 boot=${boot}',
		'# sequence ns kind denied pid tid uid euid loginuid session arg label',
	]
	for i in 0 .. retained {
		sequence := total - retained + 1 + i
		lines << '${sequence} ${sequence * 1000} 7 1 42 42 1001 1001 1001 3 80 bind'
	}
	lines << ''
	return lines.join('\n')
}

fn run(dir string, extra string) int {
	return os.system('${os.quoted_path(os.join_path(dir, 'collector'))} --once --source ${os.quoted_path(os.join_path(dir, 'source'))} --directory ${os.quoted_path(os.join_path(dir, 'log'))} --settings ${os.quoted_path(os.join_path(dir, 'audit.conf'))} ${extra} 2>${os.quoted_path(os.join_path(dir, 'stderr'))}')
}

fn command(dir string, operation string) os.Result {
	return os.exec([os.join_path(dir, 'collector'), operation, '--source', os.join_path(dir,
		'source'), '--directory', os.join_path(dir, 'log'), '--settings',
		os.join_path(dir, 'audit.conf')])
}

fn replace_fixture_file(path string, text string) ! {
	os.write_file(path + '.new', text)!
	os.rename(path + '.new', path)!
}

fn wait_for_log(mut process os.Process, path string, last int) bool {
	for _ in 0 .. 200 {
		if !process.is_alive() { return false }
		if text := os.read_file(path) {
			if text.contains(' seq=${last} ') { return true }
		}
		time.sleep(10 * time.millisecond)
	}
	return false
}

fn test_continuous_collector_reopens_settings_in_place() ! {
	dir := os.join_path(os.temp_dir(), 'vinix-events-restart-${os.getpid()}')
	os.mkdir(dir, mode: 0o700)!
	defer { os.rmdir_all(dir) or {} }
	binary := os.join_path(dir, 'collector')
	built := os.exec([@VEXE, '-cc', 'cc', '-gc', 'none', '-manualfree', '-o', binary,
		os.join_path(os.dir(os.dir(@FILE)), 'events.v')])
	assert built.exit_code == 0, built.output
	source := os.join_path(dir, 'source')
	settings := os.join_path(dir, 'audit.conf')
	log_dir := os.join_path(dir, 'log')
	log := os.join_path(log_dir, 'events.log')
	os.write_file(source, snapshot_text(256, 256))!
	status := command(dir, '--status')
	assert status.exit_code == 0 && status.output.contains('collector stopped\n')
	assert command(dir, '--status-json').output.contains('"collector_running":false')
	overlong := snapshot_text(256, 256) + 'x'.repeat(256 * 1024)
	replace_fixture_file(source, overlong)!
	assert command(dir, '--flush').output.contains('exceeds 262144 bytes')
	assert !os.exists(log)
	replace_fixture_file(source, snapshot_text(256, 256))!
	mut process := os.new_process(binary)
	defer {
		if process.is_alive() {
			process.signal_term()
			process.wait()
		}
		process.close()
	}
	args := ['--source', source, '--directory', log_dir, '--settings', settings, '--interval-ms', '10']
	process.set_args(args)
	process.run()
	assert process.pid > 0 && wait_for_log(mut process, log, 256)
	pid := process.pid
	assert command(dir, '--status').output.contains('collector running\n')
	assert command(dir, '--status-json').output.contains('"collector_running":true')
	check_duplicate_refused(binary, args)

	// A restarted executable rereads configuration while keeping its PID.
	// The earlier large batch stays in the previous slot after it rotates.
	replace_fixture_file(settings, 'max_bytes = 4096\n')!
	time.sleep(750 * time.millisecond)
	replace_fixture_file(source, snapshot_text(257, 256))!
	assert wait_for_log(mut process, log, 257)
	assert process.pid == pid && process.is_alive()
	assert command(dir, '--status').output.contains('collector running\n')
	previous := os.read_file(log + '.1')!
	assert previous.split_into_lines().len == 257
	assert previous.contains(' seq=256 ')
	assert !os.read_file(log)!.contains(' seq=256 ')

	replace_fixture_file(source, snapshot_text(258, 256))!
	assert wait_for_log(mut process, log, 258)
	mut peak_kib := 0
	for _ in 0 .. 60 {
		time.sleep(25 * time.millisecond)
		sample := os.exec(['ps', '-o', 'rss=', '-p', pid.str()])
		assert sample.exit_code == 0, sample.output
		rss := sample.output.trim_space().int()
		if rss > peak_kib { peak_kib = rss }
	}
	println('continuous collector: peak ${peak_kib} KiB during 60 samples with a full ring')
	assert peak_kib > 0 && peak_kib < 64 * 1024
	assert os.read_file(log)!.split_into_lines().len == 2
	process.signal_term()
	process.wait()
	assert os.exists(os.join_path(log_dir, '.collector.lock'))
	assert command(dir, '--status').output.contains('collector stopped\n')
	assert command(dir, '--status-json').output.contains('"collector_running":false')
}

fn check_duplicate_refused(binary string, args []string) {
	mut duplicate := os.new_process(binary)
	defer {
		if duplicate.is_alive() { duplicate.signal_term(); duplicate.wait() }
		duplicate.close()
	}
	duplicate.set_redirect_stdio()
	duplicate.set_args(args)
	duplicate.run()
	for _ in 0 .. 100 {
		if !duplicate.is_alive() { break }
		time.sleep(10 * time.millisecond)
	}
	assert !duplicate.is_alive()
	duplicate.wait()
	assert duplicate.code != 0
	assert duplicate.stderr_slurp().contains('continuous security event collection is already running')
}

fn test_status_and_concurrent_flush() ! {
	dir := os.join_path(os.temp_dir(), 'vinix-events-control-${os.getpid()}')
	os.mkdir(dir, mode: 0o700)!
	defer { os.rmdir_all(dir) or {} }
	compiler := os.exec([@VEXE, '-cc', 'cc', '-gc', 'none', '-o', os.join_path(dir,
		'collector'), os.join_path(os.dir(os.dir(@FILE)), 'events.v')])
	assert compiler.exit_code == 0, compiler.output
	os.write_file(os.join_path(dir, 'source'), snapshot_text(3, 3))!
	status := command(dir, '--status')
	assert status.exit_code == 0, status.output
	assert status.output.contains('kernel-total 3\n')
	assert status.output.contains('log-through 0\npending 3\n')
	json_status := command(dir, '--status-json')
	assert json_status.exit_code == 0, json_status.output
	assert json_status.output == '{"version":1,"boot_id":"${boot}","collector_running":false,"kernel_total":3,"kernel_retained":3,"kernel_overwritten":0,"log_through":0,"pending":3}\n'
	assert !os.exists(os.join_path(dir, 'log'))

	// Concurrent requests to a fresh directory must write only one copy.
	requests := [spawn command(dir, '--flush'), spawn command(dir, '--flush'),
		spawn command(dir, '--flush'), spawn command(dir, '--flush')]
	for request in requests {
		result := request.wait()
		assert result.exit_code == 0, result.output
		assert result.output.contains('log-through 3\npending 0\n')
	}
	log := os.join_path(dir, 'log', 'events.log')
	first := os.read_file(log)!
	assert first.split_into_lines().len == 4
	os.chmod(os.dir(log), 0o755)!
	assert command(dir, '--status').exit_code != 0
	unsafe_status := command(dir, '--status-json')
	assert unsafe_status.exit_code != 0 && !unsafe_status.output.contains('"version":')
	assert command(dir, '--flush').exit_code != 0
	os.chmod(os.dir(log), 0o700)!

	// Simulate interruption after rotation, before the new file was opened.
	os.rename(log, log + '.1')!
	os.write_file(os.join_path(dir, 'source'), snapshot_text(5, 5))!
	rotated := command(dir, '--status')
	assert rotated.exit_code == 0, rotated.output
	assert rotated.output.contains('log-through 3\npending 2\n')
	rotated_json := command(dir, '--status-json')
	assert rotated_json.exit_code == 0 && rotated_json.output.contains('"log_through":3,"pending":2')
	assert !os.exists(log)
	flushed := command(dir, '--flush')
	assert flushed.exit_code == 0, flushed.output
	assert flushed.output.contains('log-through 5\npending 0\n')
	assert os.read_file(log + '.1')! == first
	lines := os.read_file(log)!.split_into_lines()
	assert lines.len == 2 && lines[0].contains(' seq=4 ') && lines[1].contains(' seq=5 ')
	next_boot := 'ffeeddccbbaa99887766554433221100'
	os.write_file(os.join_path(dir, 'source'), snapshot_text(10, 5).replace('boot=${boot}',
		'boot=${next_boot}').replace('dropped=0', 'dropped=5'))!
	new_boot_status := command(dir, '--status-json')
	assert new_boot_status.exit_code == 0, new_boot_status.output
	assert new_boot_status.output == '{"version":1,"boot_id":"${next_boot}","collector_running":false,"kernel_total":10,"kernel_retained":5,"kernel_overwritten":5,"log_through":0,"pending":10}\n'
	assert os.read_file(log)!.split_into_lines() == lines
}

fn test_collector() ! {
	dir := os.join_path(os.temp_dir(), 'vinix-events-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer { os.rmdir_all(dir) or {} }
	built := os.execute('${os.quoted_path(@VEXE)} -cc cc -gc none -o ${os.quoted_path(os.join_path(dir, 'collector'))} ${os.quoted_path(os.join_path(os.dir(os.dir(@FILE)), 'events.v'))}')
	assert built.exit_code == 0, built.output
	log := os.join_path(dir, 'log', 'events.log')

	os.write_file(os.join_path(dir, 'source'), snapshot_text(3, 3))!
	assert run(dir, '') == 0
	first := os.read_file(log)!
	assert first.split_into_lines().len == 4
	assert first.contains('event boot=${boot} seq=3 ') && first.contains(' kind=network result=denied pid=42 ')
		&& first.contains(' login=1001 session=3 arg=80 label=bind')
	assert os.stat(log)!.mode & 0o777 == 0o600
	assert os.stat(os.join_path(dir, 'log'))!.mode & 0o777 == 0o700
	// Again, nothing new: nothing written. Then two more.
	assert run(dir, '') == 0
	assert os.read_file(log)! == first
	os.write_file(os.join_path(dir, 'source'), snapshot_text(5, 5))!
	assert run(dir, '') == 0
	assert os.read_file(log)!.split_into_lines().len == 6

	// Setting aside: a small size, two kept.
	os.write_file(os.join_path(dir, 'audit.conf'), 'max_bytes = 4096\nkeep_files = 2\nmax_age_days = 0\n')!
	os.chmod(os.join_path(dir, 'audit.conf'), 0o644)!
	mut total := 5
	for _ in 0 .. 6 {
		total += 40
		os.write_file(os.join_path(dir, 'source'), snapshot_text(total, 40))!
		assert run(dir, '') == 0
	}
	names := os.ls(os.join_path(dir, 'log'))!
	assert 'events.log' in names && 'events.log.1' in names && 'events.log.2' in names
	assert names.len == 3, names.str()
	// Every record that is still kept is there once, in order across files.
	mut kept := []int{}
	for name in ['events.log.2', 'events.log.1', 'events.log'] {
		for line in os.read_file(os.join_path(dir, 'log', name))!.split_into_lines() {
			if line.starts_with('event ') {
				kept << line.all_after(' seq=').all_before(' ').int()
			}
		}
	}
	for i in 1 .. kept.len {
		assert kept[i] == kept[i - 1] + 1, 'records ${kept[i - 1]} and ${kept[i]} are adjacent in the logs'
	}
	assert kept[kept.len - 1] == total

	// A gap is written as a gap.
	total += 400
	os.write_file(os.join_path(dir, 'source'), snapshot_text(total, 256))!
	assert run(dir, '') == 0
	assert os.read_file(log)!.contains('loss boot=${boot} first=${total - 399} last=${total - 256} count=144 ')

	// What it will not do.
	os.write_file(os.join_path(dir, 'source'), 'not a snapshot\n')!
	assert run(dir, '') != 0
	os.write_file(os.join_path(dir, 'source'), snapshot_text(total + 1, 1))!
	os.chmod(os.join_path(dir, 'log'), 0o777)!
	assert run(dir, '') != 0
	assert os.read_file(os.join_path(dir, 'stderr'))!.contains("not root's alone")
	os.chmod(os.join_path(dir, 'log'), 0o700)!
	os.rename(log, log + '.real')!
	os.symlink(log + '.real', log)!
	assert run(dir, '') != 0
	os.rm(log)!
	os.rename(log + '.real', log)!
	os.write_file(os.join_path(dir, 'audit.conf'), 'keep_files = 0\n')!
	assert run(dir, '') != 0
	os.chmod(os.join_path(dir, 'audit.conf'), 0o666)!
	assert run(dir, '') != 0
}

// Half a line left by a collector that was killed mid-write does not eat
// the record that follows it.
fn test_half_a_line() ! {
	dir := os.join_path(os.temp_dir(), 'vinix-events-half-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(os.join_path(dir, 'log'))!
	os.chmod(os.join_path(dir, 'log'), 0o700)!
	defer { os.rmdir_all(dir) or {} }
	built := os.execute('${os.quoted_path(@VEXE)} -cc cc -gc none -o ${os.quoted_path(os.join_path(dir, 'collector'))} ${os.quoted_path(os.join_path(os.dir(os.dir(@FILE)), 'events.v'))}')
	assert built.exit_code == 0, built.output
	log := os.join_path(dir, 'log', 'events.log')
	os.write_file(log, 'event boot=${boot} seq=1 ns=1000 collected=1 kind=network result=denied pid=42 tid=42 uid=1001 euid=1001 login=1001 session=3 arg=80 label=bind\nevent boot=${boot} seq=2 ns=20')!
	os.chmod(log, 0o600)!
	os.write_file(os.join_path(dir, 'source'), snapshot_text(3, 3))!
	assert run(dir, '') == 0
	lines := os.read_file(log)!.split_into_lines()
	// The whole record 1, the half of 2, then 2 and 3 whole.
	assert lines.len == 4
	assert lines[2].starts_with('event boot=${boot} seq=2 ns=2000 ') && lines[3].contains(' seq=3 ')
}
