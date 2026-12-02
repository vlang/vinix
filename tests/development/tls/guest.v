// SPDX-License-Identifier: GPL-2.0-or-later
module main

import net
import os
import sourcecommand
import time

#include <fcntl.h>
#include <grp.h>
#include <signal.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.setgroups(uint, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.umask(u32) u32

const openssl = '/usr/bin/openssl'
const hostname = 'https.vinix.test'
const body = '{"answer":42}'
const response = 'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${body.len}\r\nConnection: close\r\n\r\n${body}'
const environment = {
	'LC_ALL':       'C'
	'OPENSSL_CONF': '/dev/null'
	'TMPDIR':       '/work'
}

struct Server {
	address string
	work    string
}

fn checked(args []string) !string {
	result := sourcecommand.capture_full([openssl, ...args], environment, 15, 16 * 1024,
		unsafe { nil })!
	if result.status != 0 {
		return error('openssl ${args[0]} exited ${result.status}: ${result.stderr}')
	}
	return result.stdout
}

fn certificate_authority(path string, name string) ! {
	checked(['req', '-new', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256', '-noenc',
		'-subj', '/CN=${name}', '-days', '1', '-addext', 'basicConstraints=critical,CA:TRUE', '-addext',
		'keyUsage=critical,keyCertSign,cRLSign', '-keyout', path + '.key', '-out', path + '.crt'])!
}

fn certificates(work string) ! {
	certificate_authority(work + '/ca', 'Vinix fixture CA')!
	certificate_authority(work + '/wrong', 'Unrelated fixture CA')!
	os.write_file(work + '/server.ext', 'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:${hostname}\n')!
	checked(['req', '-new', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256', '-noenc', '-subj',
		'/CN=fixture leaf', '-keyout', work + '/server.key', '-out', work + '/server.csr'])!
	checked(['x509', '-req', '-in', work + '/server.csr', '-CA', work + '/ca.crt', '-CAkey',
		work + '/ca.key', '-days', '1', '-set_serial', '1', '-extfile', work + '/server.ext', '-out',
		work + '/server.crt'])!
	for name in ['ca.key', 'wrong.key', 'server.key'] {
		key := os.lstat(work + '/' + name)!
		if key.get_filetype() != .regular || key.uid != 1000 || key.mode & 0o777 != 0o600 {
			return error('fixture key is not private to the ordinary account')
		}
	}
}

fn (server Server) request(protocol string, authority string, expected_name string) !sourcecommand.Output {
	mut input := os.open(server.work + '/request')!
	defer { input.close() }
	return sourcecommand.capture_input([openssl, 's_client', '-connect', server.address, '-servername',
		hostname, '-verify_hostname', expected_name, '-verify_return_error', '-CAfile',
		server.work + '/' + authority + '.crt', '-no-CApath', '-no-CAstore', '-brief', '-ign_eof',
		protocol], environment, input.fd, 10, 16 * 1024)
}

fn verify_exchange(pid int, context voidptr) ! {
	server := unsafe { &Server(context) }
	deadline := time.sys_mono_now() + u64(10 * time.second)
	log := server.work + '/server.log'
	for {
		if sourcecommand.child_exited(pid)! {
			return error('HTTPS server exited before listening: ${os.read_file(log)!}')
		}
		if os.read_file(log)!.split_into_lines().contains('ACCEPT') { break }
		if time.sys_mono_now() >= deadline {
			return error('HTTPS server readiness expired: ${os.read_file(log)!}')
		}
		time.sleep(20 * time.millisecond)
	}
	for protocol, version in {
		'-tls1_2': 'TLSv1.2'
		'-tls1_3': 'TLSv1.3'
	} {
		result := server.request(protocol, 'ca', hostname)!
		if result.status != 0 || result.stdout != response
			|| !result.stderr.contains('Protocol version: ${version}')
			|| !result.stderr.contains('Verification: OK') {
			return error('${version} HTTPS exchange failed (${result.status}): ${result.stdout}, ${result.stderr}')
		}
		println('HTTPS PASS ${version} verified certificate and exact HTTP 200 JSON response')
	}
	for control, rejection in {
		'trust':    'unable to get local issuer certificate'
		'hostname': 'hostname mismatch'
	} {
		authority := if control == 'trust' { 'wrong' } else { 'ca' }
		name := if control == 'hostname' { 'wrong.vinix.test' } else { hostname }
		result := server.request('-tls1_3', authority, name)!
		if result.status != 1 || result.stdout != '' || !result.stderr.contains(rejection) {
			return error('HTTPS ${control} control failed (${result.status}): ${result.stderr}')
		}
		println('HTTPS PASS rejected ${control}')
	}
	if C.kill(-pid, C.SIGTERM) != 0 { return error('could not retire HTTPS server group') }
	ending := time.sys_mono_now() + u64(3 * time.second)
	for !sourcecommand.child_exited(pid)! {
		if time.sys_mono_now() >= ending { return error('HTTPS server retirement expired') }
		time.sleep(10 * time.millisecond)
	}
}

fn workspace(work string) ! {
	defer { os.rmdir_all(work) or {} }
	certificates(work)!
	www := work + '/www'
	os.mkdir(www, mode: 0o700)!
	os.write_file(www + '/answer.json', response)!
	os.write_file(work + '/request', 'GET /answer.json HTTP/1.1\r\nHost: ${hostname}\r\nConnection: close\r\n\r\n')!
	mut socket := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := socket.addr()!.port()!
	socket.close()!
	if port < 1024 { return error('HTTPS requires an unprivileged port') }
	server := Server{ address: '127.0.0.1:${port}', work: work }
	result := sourcecommand.run_logged_owned([openssl, 's_server', '-accept', server.address, '-cert',
		work + '/server.crt', '-key', work + '/server.key', '-HTTP', '-http_server_binmode',
		'-min_protocol', 'TLSv1.2'], environment, unsafe { nil },
		work + '/server.log', false, www, verify_exchange, unsafe { &server }, 1)!
	if result.status != -C.SIGTERM {
		return error('HTTPS server exited outside its owned retirement')
	}
}

fn qualify() ! {
	os.mkdir('/work', mode: 0o700)!
	os.chown('/work', 1000, 1000)!
	if C.setgroups(0, unsafe { nil }) != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0
		|| os.getuid() != 1000 || os.geteuid() != 1000
		|| os.getgid() != 1000 || os.getegid() != 1000 {
		return error('could not establish the ordinary account')
	}
	C.umask(0o077)
	version := checked(['version'])!.trim_space()
	if !version.starts_with('OpenSSL 3.3.7 ') {
		return error('unexpected OpenSSL version: ${version}')
	}
	println('HTTPS UID/GID 1000: ${version}')
	for round in 1 .. 3 {
		work := '/work/run-${round}'
		os.mkdir(work, mode: 0o700)!
		workspace(work)!
		if os.exists(work) { return error('HTTPS private workspaces were not retired') }
		println('HTTPS PASS workspace ${round} and owned process retirement')
	}
}

fn main() {
	// x86 kernel messages already reach COM1. Direct the fixture's verdicts there.
	$if amd64 {
		fd := C.open(c'/dev/com1', C.O_WRONLY | C.O_CLOEXEC)
		if fd >= 0 {
			C.dup2(fd, 1)
			C.dup2(fd, 2)
			if fd > 2 { C.close(fd) }
		}
	}
	println('HWTEST START native-https')
	qualify() or {
		eprintln('HTTPS FAIL ${err}')
		for { time.sleep(time.second) }
	}
	println('HWTEST END native-https')
	for { time.sleep(time.second) }
}
