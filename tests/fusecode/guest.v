// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import net.http
import os
import time

const fixture = '/tmp/fusecode-smoke'
const endpoint = 'http://127.0.0.1:8095'

struct Reply {
	ok         bool
	token      string
	text       string
	session_id string
}

fn main() {
	if os.base(os.args[0]) == 'claude' {
		if os.getwd() != fixture || os.args.last() != 'hello from Vinix' {
			exit(1)
		}
		println('{"result":"provider fixture passed","session_id":"fixture"}')
		return
	}
	run_smoke() or {
		report('FUSECODE_SMOKE_FAIL ${err}')
		for { time.sleep(time.second) }
	}
	report('FUSECODE_SMOKE_PASS')
	for { time.sleep(time.second) }
}

fn run_smoke() ! {
	$if fusecode_desktop_smoke ? {
		desktop_smoke()!
	} $else {
		smoke()!
	}
}

fn desktop_smoke() ! {
	os.mkdir_all('/run')!
	os.mkdir_all('/root/.config')!
	os.write_file('/root/.vinix-user', 'version=1\nname=46757365436f64652054657374\nkdf=scrypt\n' +
		'n=16384\nr=8\np=1\nsalt=00112233445566778899aabbccddeeff\n' +
		'hash=00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff\n')!
	os.chmod('/root/.vinix-user', 0o600)!
	os.setenv('VINIX_SYSTEM_SESSION', '1', true)
	mut desktop := os.new_process('/usr/bin/vinix-desktop')
	desktop.set_args(['--open=FuseCode'])
	desktop.run()
	defer {
		desktop.signal_kill()
		desktop.wait()
		desktop.close()
	}
	deadline := time.now().add(60 * time.second)
	for time.now() < deadline && desktop.is_alive() {
		page := request(.get, '/pair', '') or {
			time.sleep(250 * time.millisecond)
			continue
		}
		if page.status_code == 200 && page.body.contains('<title>FuseCode Headless</title>') {
			return
		}
		return error('The FuseCode desktop launcher served an unexpected page')
	}
	return error('The FuseCode desktop launcher did not start a server')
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

fn smoke() ! {
	os.mkdir_all(fixture)!
	os.symlink('/sbin/init', '${fixture}/claude')!
	mut server := os.new_process('/usr/bin/fusecode')
	server.set_environment({
		'PATH': '${fixture}:/usr/bin:/bin'
	})
	server.set_work_folder(fixture)
	server.set_redirect_stdio()
	server.run()
	defer {
		server.signal_kill()
		server.wait()
		server.close()
	}
	mut output := ''
	for _ in 0 .. 100 {
		output += server.stdout_read()
		if output.contains('Listening on ${endpoint}/') { break }
		if !server.is_alive() {
			return error('FuseCode exited during startup: ${server.stderr_read()}')
		}
		time.sleep(50 * time.millisecond)
	}
	credential := output.all_after('${endpoint}/pair#').all_before('\n').trim_space()
	if credential.len != 48 {
		return error('FuseCode did not print a local pairing URL: ${output}')
	}
	page := request(.get, '/pair', '')!
	if page.status_code != 200 || !page.body.contains('<title>FuseCode Headless</title>') {
		return error('FuseCode did not serve its browser UI')
	}
	pair_body := json2.encode({
		'credential': credential
	}, escape_unicode: true, time_as_unix: true)
	pair := request(.post, '/api/pair', pair_body)!
	session := json2.decode[Reply](pair.body)!
	if pair.status_code != 200 || !session.ok || session.token.len != 48 {
		return error('FuseCode pairing failed with HTTP ${pair.status_code}')
	}
	if request(.post, '/api/pair', pair_body)!.status_code != 401 {
		return error('FuseCode accepted a reused pairing credential')
	}
	response := request(.post, '/api/run', json2.encode({
		'token':    session.token
		'provider': 'claude'
		'prompt':   'hello from Vinix'
	}, escape_unicode: true, time_as_unix: true))!
	result := json2.decode[Reply](response.body)!
	if response.status_code != 200 || !result.ok || result.text != 'provider fixture passed'
		|| result.session_id == '' {
		return error('FuseCode did not return the provider response: ${response.body}')
	}
}

fn request(method http.Method, route string, body string) !http.Response {
	return http.fetch(
		url:                      endpoint + route
		method:                   method
		header:                   http.new_header_from_map({
			.content_type: 'application/json'
		})
		data:                     body
		read_timeout:             5 * time.second
		write_timeout:            5 * time.second
		disable_connection_reuse: true
	)
}
