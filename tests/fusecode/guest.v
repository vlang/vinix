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
	smoke() or {
		report('FUSECODE_SMOKE_FAIL ${err}')
		for { time.sleep(time.second) }
	}
	report('FUSECODE_SMOKE_PASS')
	for { time.sleep(time.second) }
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
