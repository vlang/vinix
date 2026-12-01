// SPDX-License-Identifier: GPL-2.0-or-later
// Guest init for FuseCode and local fixtures for both provider CLI protocols.
module main

import desktop.windowfb
import db.sqlite
import io
import os
import time

#include <sys/reboot.h>

fn C.reboot(i32) i32

const fixture_dir = '/tmp/fusecode-test'
const test_prompt = 'vinix native composer'
const timeout = 60_000

fn provider(name string) {
	if '--version' in os.args {
		println(if name == 'claude' { '2.1.90 (Claude Code)' } else { 'codex-cli 0.130.0' })
		return
	}
	if name == 'claude' && '--input-format' !in os.args { return }
	if name == 'codex' && ('exec' !in os.args || '--json' !in os.args || os.args.last() != '-') {
		return
	}
	request := if name == 'claude' {
		os.get_line()
	} else {
		data := io.read_all(reader: os.stdin(), read_to_end_of_stream: true) or { panic(err) }
		data.bytestr()
	}
	path := '${fixture_dir}/${name}.prompt'
	os.write_file(path + '.tmp', request) or { panic(err) }
	os.mv(path + '.tmp', path) or { panic(err) }
	if !request.contains(test_prompt) { return }
	if name == 'claude' {
		println('{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Vinix Claude fixture"}]}}')
		println('{"type":"result","subtype":"success","result":"Vinix Claude fixture","session_id":"vinix-fixture"}')
	} else {
		println('{"type":"thread.started","thread_id":"vinix-fixture"}')
		println('{"type":"item.completed","item":{"id":"message-1","type":"agent_message","text":"Vinix Codex fixture"}}')
		println('{"type":"turn.completed","usage":{"input_tokens":5,"output_tokens":6}}')
	}
}

fn send(mut connection windowfb.Connection, kind windowfb.Kind, value int, text string) ! {
	message := windowfb.message(kind, 0, 0, value, text)!
	connection.send(&message)!
}

fn receive(mut connection windowfb.Connection, mut message windowfb.Message) ! {
	for !connection.receive(&message)! {
		if !connection.wait(timeout)! { return error('FuseCode did not send a window message') }
	}
}

fn connect(mut listener windowfb.Listener, mut child os.Process) !&windowfb.Connection {
	deadline := time.ticks() + timeout
	for child.is_alive() && time.ticks() < deadline {
		if connection := listener.accept() { return connection }
		time.sleep(20 * time.millisecond)
	}
	return error('FuseCode did not connect to the window server')
}

fn wait_for_paint(mut connection windowfb.Connection, surface &windowfb.Surface) ! {
	mut message := windowfb.Message{}
	for _ in 0 .. 40 {
		receive(mut connection, mut message)!
		if message.kind != .present { continue }
		redrawn := unsafe {
			// Compare the chat background with the distinctly coloured Send button.
			surface.back[80 * surface.width + surface.width - 30] !=
				surface.back[(surface.height - 25) * surface.width + surface.width - 30]
		}
		send(mut connection, .frame_done, message.value, '')!
		if redrawn { return }
	}
	return error('FuseCode did not draw the composer')
}

fn check() ! {
	os.unsetenv('DISPLAY')
	os.unsetenv('WAYLAND_DISPLAY')
	os.mkdir_all(fixture_dir)!
	os.mkdir_all(fixture_dir + '/home')!
	os.mkdir_all(fixture_dir + '/session')!
	os.chmod(fixture_dir + '/session', 0o700)!
	os.symlink('/sbin/init', fixture_dir + '/claude')!
	os.symlink('/sbin/init', fixture_dir + '/codex')!
	os.setenv('PATH', fixture_dir + ':/usr/bin:/bin', true)
	os.setenv('HOME', fixture_dir + '/home', true)
	os.setenv('VINIX_SESSION_RUNTIME', fixture_dir + '/session', true)
	os.setenv('ANTHROPIC_API_KEY', 'vinix-fixture', true)
	os.setenv('CODEX_API_KEY', 'vinix-fixture', true)
	path := windowfb.socket_path()
	mut listener := windowfb.listen(path)!
	defer { listener.close() }
	claude_db := fixture_dir + '/claude.sqlite3'
	check_provider(mut listener, 'claude')!
	mut db := sqlite.connect(fixture_dir + '/codex.sqlite3')!
	defer { db.close() or {} }
	// Reuse the model migration markers, with no existing conversation or
	// locked model. Index 9 is this revision's first Codex model.
	db.exec("attach database '${claude_db}' as initial;")!
	db.exec('create table app_settings (key text primary key, value text not null);')!
	db.exec('insert into app_settings select key, value from initial.app_settings;')!
	db.exec("insert or replace into app_settings (key, value) values ('selected_model', '9');")!
	check_provider(mut listener, 'codex')!
}

fn check_provider(mut listener windowfb.Listener, name string) ! {
	database_path := '${fixture_dir}/${name}.sqlite3'
	os.setenv('FUSECODE_DATA_DIR', '${fixture_dir}/${name}-data', true)
	os.setenv('FUSECODE_DB_PATH', database_path, true)
	mut child := os.new_process('/usr/bin/fusecode')
	child.set_work_folder(fixture_dir + '/home')
	child.run()
	defer {
		if child.is_alive() { child.signal_kill() }
		child.wait()
		child.close()
	}
	mut connection := connect(mut listener, mut child)!
	defer { connection.close() }
	mut message := windowfb.Message{}
	receive(mut connection, mut message)!
	if message.kind != .create || message.text() != 'FuseCode' {
		return error('unexpected initial window request from FuseCode')
	}
	frame := '${fixture_dir}/${name}.frame'
	mut surface := windowfb.create_surface(frame, int(message.x), int(message.y))!
	defer { surface.close() }
	created := windowfb.message(.created, surface.width, surface.height, surface.stride, frame)!
	connection.send(&created)!
	configured := windowfb.message(.configure, surface.width, surface.height, 0, '')!
	connection.send(&configured)!
	send(mut connection, .focus, 1, '')!
	wait_for_paint(mut connection, &surface)!
	report('FUSECODE NATIVE: ${name} composer painted')
	if name == 'claude' {
		check_settings(mut listener, mut connection)!
	}
	points := test_prompt.runes().map(int(it).str()).join(':')
	send(mut connection, .keys, 0, '\x1b[0;1:1;${points}u')!
	send(mut connection, .keys, 0, '\x1b[13;5:1u')!
	transcript_path := '${fixture_dir}/${name}.prompt'
	deadline := time.ticks() + timeout
	for time.ticks() < deadline {
		if os.is_file(transcript_path) { break }
		if connection.wait(100)! && connection.receive(&message)! && message.kind == .present {
			send(mut connection, .frame_done, message.value, '')!
		}
	}
	transcript := os.read_file(transcript_path) or { return error('${name} fixture did not receive a prompt') }
	if !transcript.contains(test_prompt) {
		return error('${name} fixture received the wrong prompt (${transcript.len} bytes)')
	}
	expected := if name == 'claude' { 'Vinix Claude fixture' } else { 'Vinix Codex fixture' }
	if !wait_for_reply(mut connection, database_path, expected)! {
		return error('${name} response was not saved in the conversation')
	}
	send(mut connection, .close, 0, '')!
	close_deadline := time.ticks() + timeout
	for child.is_alive() && time.ticks() < close_deadline {
		time.sleep(20 * time.millisecond)
	}
	if child.is_alive() { return error('FuseCode did not close') }
	child.wait()
	if child.code != 0 { return error('FuseCode exited with status ${child.code}') }
}

fn check_settings(mut listener windowfb.Listener, mut parent windowfb.Connection) ! {
	// Open the settings chooser with Ctrl+, and accept the child window.
	send(mut parent, .keys, 0, '\x1b[44;5:1u')!
	deadline := time.ticks() + timeout
	mut message := windowfb.Message{}
	for time.ticks() < deadline {
		if child := listener.accept() {
			mut dialog := child
			defer { dialog.close() }
			receive(mut dialog, mut message)!
			if message.kind != .create || message.text() != 'FuseCode Settings' {
				return error('unexpected FuseCode settings window')
			}
			path := fixture_dir + '/settings.frame'
			mut surface := windowfb.create_surface(path, int(message.x), int(message.y))!
			defer { surface.close() }
			created := windowfb.message(.created, surface.width, surface.height, surface.stride, path)!
			dialog.send(&created)!
			for _ in 0 .. 20 {
				receive(mut dialog, mut message)!
				if message.kind == .present {
					send(mut dialog, .frame_done, int(message.value), '')!
					send(mut dialog, .close, 0, '')!
					report('FUSECODE NATIVE: settings dialog painted')
					return
				}
			}
			return error('FuseCode settings did not paint')
		}
		if parent.wait(100)! && parent.receive(&message)! && message.kind == .present {
			send(mut parent, .frame_done, message.value, '')!
		}
	}
	return error('FuseCode did not open its settings dialog')
}

fn wait_for_reply(mut connection windowfb.Connection, database_path string, expected string) !bool {
	mut db := sqlite.connect(database_path)!
	defer { db.close() or {} }
	deadline := time.ticks() + timeout
	mut message := windowfb.Message{}
	for time.ticks() < deadline {
		rows := db.exec("select content from chat_messages where content = '${expected}' limit 1") or {
			[]sqlite.Row{}
		}
		if rows.len > 0 { return true }
		if connection.wait(100)! && connection.receive(&message)! && message.kind == .present {
			send(mut connection, .frame_done, message.value, '')!
		}
	}
	return false
}

fn report(message string) {
	$if amd64 {
		mut serial := os.open_append('/dev/com1') or { panic(err) }
		serial.writeln(message) or { panic(err) }
		serial.close()
	} $else {
		println(message)
		flush_stdout()
	}
}

fn main() {
	name := os.file_name(os.args[0])
	if name in ['claude', 'codex'] {
		provider(name)
		return
	}
	report('FUSECODE NATIVE: starting guest check')
	check() or {
		report('FUSECODE NATIVE FAIL: ${err}')
		C.reboot(C.RB_POWER_OFF)
		return
	}
	report('FUSECODE NATIVE PASS: native window, composer, Claude and Codex conversations')
	C.reboot(C.RB_POWER_OFF)
}
