// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import os

#include <stdlib.h>
#include <unistd.h>

fn C.mkdtemp(&char) &char
fn C.getuid() u32

fn run(binary string, args []string) os.Result {
	mut process := os.new_process(binary)
	defer { process.close() }
	process.set_args(args)
	process.set_redirect_stdio()
	process.run()
	output := process.stdout_slurp() + process.stderr_slurp()
	process.wait()
	return os.Result{ exit_code: process.code, output: output }
}

fn check_tail(binary string) ! {
	temporary := os.join_path(os.temp_dir(), 'vinix-tail-native-XXXXXX')
	if isnil(C.mkdtemp(&char(temporary.str))) {
		return error('could not create a private tail fixture')
	}
	home := os.real_path(temporary)
	defer { os.rmdir_all(home) or {} }
	os.setenv('HOME', home, true)
	journal := diagnosticlog.session(home)!
	start := diagnosticlog.event(.service_started, 'private-service', 214, 0)
	journal.append(start)!
	dir := os.join_path(home, '.vinix-diagnostics')
	previous := os.join_path(dir, 'events.previous.jsonl')
	active := os.join_path(dir, 'events.jsonl')
	boot := '00112233-4455-4677-8899-aabbccddeeff'
	older := diagnosticlog.Event{ ...start, boot_id: boot, uptime_ms: 100 }
	first := diagnosticlog.Event{ ...older, pid: 702, uptime_ms: 110 }
	second := diagnosticlog.Event{ ...older, pid: 209, uptime_ms: 105 }
	foreign := diagnosticlog.Event{ ...second, component: 'other-service' }
	os.write_file(previous, '${diagnosticlog.json_line(older)}\n${diagnosticlog.json_line(first)}\n')!
	os.chmod(previous, 0o600)!
	os.write_file(active, '${diagnosticlog.json_line(second)}\n${diagnosticlog.json_line(foreign)}\n')!
	filters := ['--session', '--boot-id', boot, '--kind', 'service_started', '--component',
		'private-service', '--uptime-from-ms', '105', '--uptime-to-ms', '110']
	result := run(binary, ['tail', '2', ...filters])
	if result.exit_code != 0
		|| result.output != '${diagnosticlog.json_line(first)}\n${diagnosticlog.json_line(second)}\n' {
		return error('tail did not return the expected private records in journal order: ${result.output}')
	}
	denied := run(binary, ['tail', '1', '--system'])
	if denied.exit_code != 1 || !denied.output.contains('require root') || denied.output.contains('"version":') {
		return error('ordinary account was allowed to read system records: ${denied.output}')
	}
}

fn main() {
	if os.args.len != 2 || C.getuid() == 0 {
		eprintln('usage: run as an ordinary user with the path to the native vinix-diagnostics executable')
		exit(2)
	}
	check_tail(os.real_path(os.args[1])) or {
		eprintln(err.msg())
		exit(1)
	}
	println('DIAGNOSTICS TAIL PASS bounded private snapshot, composed filters and ordinary-user system denial')
}
