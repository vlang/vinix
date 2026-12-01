// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import json2
import desktop.diagnosticlog
import desktop.packagecore

struct HostedChildReceipt {
	arguments []string
	home string
	display string
	authority string
	input string
}

fn check_hosted_literal_child() ! {
	root := os.temp_dir() + '/vinix-hosted-argv-' + os.getpid().str()
	os.mkdir(root)!
	os.chmod(root, 0o700)!
	defer { os.rmdir_all(root) or {} }
	path := root + '/fresh'
	values := ['run', 'org.example.signed-app', '/home/alex/é space; $(literal).txt', '', '--uid', '$(touch /tmp/forbidden-x11-argv)']
	child := desktop_spawn_x11_program(os.executable(), path, 900, 660, '/usr/bin/true', values, true, false, false, false) or { return error('host spawn failed') }
	assert C.write(child.input, c'ping', 4) == 4
	C.close(child.input)
	mut status := 0
	assert C.waitpid(child.pid, &status, 0) == child.pid && status == 0
	C.close(child.status)
	receipt := json2.decode[HostedChildReceipt](os.read_file(path+'.log')!)!
	assert receipt.arguments.len == 12
	assert receipt.arguments[1].starts_with(':') && receipt.arguments[2] == path
	assert receipt.arguments[3..] == ['900x660x24', '--package', '/usr/bin/true', ...values]
	assert receipt.home == desktop_home && receipt.display == '' && receipt.authority == ''
	assert receipt.input == 'ping'
	assert os.stat(path+'.log')!.mode & 0o777 == 0o600
	assert !os.exists('/tmp/forbidden-x11-argv')
	// Existing diagnostics are never truncated or followed and no child runs.
	os.write_file(root+'/victim', 'unchanged')!
	os.symlink(root+'/victim', root+'/blocked.log')!
	blocked := desktop_spawn_x11_program(os.executable(), root+'/blocked', 1, 1, '/usr/bin/true', values, true, false, false, false) or { return error('refusal child missing') }
	C.close(blocked.input)
	assert C.waitpid(blocked.pid, &status, 0) == blocked.pid && status == 126 << 8
	C.close(blocked.status)
	assert os.read_file(root+'/victim')! == 'unchanged'
	println('HOSTED ARGV PASS: real execve child receives literal package/document vector, private input/log and account home; ambient display/authority omitted; preexisting log refused')
}

fn check_hosted_diagnostics() ! {
	home := os.temp_dir() + '/vinix-hosted-diagnostics-' + os.getpid().str()
	os.mkdir(home)!
	os.chmod(home, 0o700)!
	defer { os.rmdir_all(home) or {} }
	for mode in ['app-signal', 'app-failure', 'bridge-failure', 'normal-close', 'bad-record'] {
		child := desktop_spawn_x11_program(os.executable(), home + '/' + mode, 1, 1,
			'/usr/bin/true', [mode, '/private/file.txt', 'private-value'], true, false, false, false) or {
			return error('could not start the hosted diagnostics fixture')
		}
		mut app := HostedX11App{
			host_pid: child.pid
			input_fd: child.input
			host_status_fd: child.status
			diagnostic_component: 'hosted-package'
		}
		if mode == 'normal-close' {
			app.close_app()
			assert desktop_wait_child(child.pid) == 23 << 8
		} else {
			for _ in 0 .. 1000 {
				if app.reap_host(home) { break }
				desktop_sleep_ms(1)
			}
		}
		assert app.host_pid == -1 && app.input_fd == -1 && app.host_status_fd == -1
		assert !app.reap_host(home)
	}
	journal := diagnosticlog.session(home)!
	summary := journal.summary()!
	assert summary.events == [diagnosticlog.Count{.process_crash, 1}, diagnosticlog.Count{.process_failed, 2}]
	raw := os.read_file(home + '/.vinix-diagnostics/events.jsonl')!
	assert raw.contains('"kind":"process_crash","component":"hosted-package","pid":5432,"value":11')
	assert raw.contains('"kind":"process_failed","component":"hosted-package","pid":5432,"value":9')
	assert raw.contains('"kind":"process_failed","component":"x11-host"') && raw.contains('"value":17}')
	assert !raw.contains('/private/file.txt') && !raw.contains('private-value')
	println('HOSTED DIAGNOSTICS PASS: bridge status, app outcomes and redacted aggregate; cleanup and malformed reports ignored')
}

fn check_hosted_software_boundary() ! {
	mut app := SoftwareApp{}
	if _ := app.open_hosted_package(packagecore.Request{ id: '../invalid' }) { assert false }
	assert app.hosted_app == unsafe { nil } && app.worker == unsafe { nil }
	if C.geteuid() != 0 {
		request := packagecore.Request{ id: 'org.example.editor'.clone(), document: '/home/alex/a space; $literal.txt'.clone() }
		app.open_hosted_package(request)!
		assert request.id == 'org.example.editor' && request.document == '/home/alex/a space; $literal.txt'
		unsafe { request.id.free(); request.document.free() }
		assert app.hosted_app != unsafe { nil } && app.hosted_app.package_session
		assert !app.hosted_app.portal_open
		app.hosted_app.handle('wine.open-file')!
		assert !app.hosted_app.portal_open
		app.hosted_app.key_input('\x0f')
		assert !app.hosted_app.portal_open
		app.close_hosted_package()
		assert app.hosted_app == unsafe { nil }
	}
	println('HOSTED SOFTWARE PASS: signed request validation and hosted document portal isolation; no package worker on refusal')
}

fn check_hosted_translations() {
	mut fonts := load_fonts()
	defer { free_fonts(mut fonts) }
	for key in ['wine.package.starting', 'wine.package.missing', 'wine.package.exited', 'wine.package.back'] {
		for language in desktop_languages {
			text := desktop_translations[language.code()][key]
			assert text.len > 0, '${language.code()} lacks ${key}'
			for point in text.runes() {
				if point in [` `, `\n`, `\t`, `\r`] { continue }
				for face in fonts {
					glyph := face.glyph_for(u32(point))
					assert glyph.width > 0 && glyph.height > 0, '${language.code()} ${key}: no glyph for ${point}'
				}
			}
		}
	}
	println('HOSTED I18N PASS: four explicit keys in all six languages render with every bundled font')
}

fn main() {
	if os.args.len >= 7 && os.args[4] == '--package' {
		match os.args[6] {
			'app-signal', 'app-failure', 'bad-record' {
				fd := os.getenv('VINIX_X11_STATUS_FD').int()
				assert fd > 2
				mut record := [i32(5432), if os.args[6] == 'app-signal' { i32(11) } else { i32(9 << 8) }, i32(1)]!
				count := if os.args[6] == 'bad-record' { sizeof(record) } else { 2 * sizeof(i32) }
				assert C.write(fd, unsafe { &record[0] }, count) == count
				return
			}
			'bridge-failure' { C._exit(17) }
			'normal-close' {
				mut byte := u8(0)
				assert C.read(0, &byte, 1) == 0
				C._exit(23)
			}
			else {}
		}
		mut bytes := [4]u8{}
		n := C.read(0, &bytes[0], 4)
		assert n == 4
		println(json2.encode(HostedChildReceipt{ arguments: os.args, home: os.getenv('HOME'),
			display: os.getenv('DISPLAY'), authority: os.getenv('XAUTHORITY'), input: bytes[..4].bytestr() }))
		return
	}
	os.setenv('DISPLAY', ':ambient', true)
	os.setenv('XAUTHORITY', '/ambient/secret', true)
	check_hosted_literal_child() or { eprintln(err); exit(1) }
	check_hosted_diagnostics() or { eprintln(err); exit(1) }
	check_hosted_software_boundary() or { eprintln(err); exit(1) }
	check_hosted_translations()
}
