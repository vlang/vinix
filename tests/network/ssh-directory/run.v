// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import io
import net
import net.openssl
import os
import time
import tools.sourcecommand

#include <signal.h>
#include <sys/resource.h>

struct C.rlimit {
mut:
	rlim_cur u64
	rlim_max u64
}

fn C.getrlimit(int, &C.rlimit) int
fn C.setrlimit(int, &C.rlimit) int
fn C.kill(int, int) int

const base = 'dc=example,dc=test'

struct Fixture {
	lookup  string
	account string
	slapd   string
	work    string
	results string
	backend u16
	front   u16
	fleet   []string
}

fn checked(args []string, output string) ! {
	result := sourcecommand.capture_full(args, {
		'LC_ALL': 'C'
	}, 30, 64 * 1024, unsafe { nil })!
	os.write_file(output, result.stdout + result.stderr)!
	if result.status != 0 { return error('${os.file_name(args[0])} failed, see ${output}') }
}

fn vacant_port() !u16 {
	mut reserve := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer { reserve.close() or {} }
	return reserve.addr()!.port()
}

fn wait_ready(pid int, port u16) ! {
	for _ in 0 .. 120 {
		if sourcecommand.child_exited(pid)! { return error('fixture service exited at startup') }
		if mut socket := net.dial_tcp('127.0.0.1:${port}') {
			socket.close()!
			return
		}
		time.sleep(25 * time.millisecond)
	}
	return error('fixture listener did not become ready')
}

fn read_exact(mut reader io.Reader, size int) ![]u8 {
	mut bytes := []u8{cap: size}
	for bytes.len < size {
		mut pending := []u8{len: size - bytes.len}
		count := reader.read(mut pending)!
		if count <= 0 { return error('short fixture frame') }
		bytes << pending[..count]
	}
	return bytes
}

// Forward the actual LDAP packets to the local slapd over loopback. The
// fixture can use PEM TLS with the same test setup across LDAP builds.
fn frame(mut reader io.Reader) !([]u8, u8) {
	mut head := read_exact(mut reader, 2)!
	if head[0] != 0x30 { return error('invalid fixture LDAP frame') }
	mut size := int(head[1])
	if size >= 128 {
		count := size - 128
		if count < 1 || count > 4 { return error('invalid fixture LDAP frame length') }
		size = 0
		for b in read_exact(mut reader, count)! {
			head << b
			size = size * 256 + int(b)
			if size > 16 * 1024 { return error('invalid fixture LDAP frame size') }
		}
	}
	if size < 5 || size > 16 * 1024 { return error('invalid fixture LDAP frame size') }
	body := read_exact(mut reader, size)!
	if body[0] != 2 || body[1] != 1 { return error('invalid fixture LDAP ID') }
	head << body
	return head, body[3]
}

fn relay(mut frontend openssl.SSLConn, upstream string) ! {
	mut backend := net.dial_tcp(upstream)!
	defer { backend.close() or {} }
	backend.set_read_timeout(3 * time.second)
	frontend.set_read_timeout(3 * time.second)
	bind_request, _ := frame(mut frontend)!
	backend.write(bind_request)!
	bind_response, _ := frame(mut backend)!
	frontend.write(bind_response)!
	for _ in 0 .. 3 {
		request, operation := frame(mut frontend)!
		backend.write(request)!
		if operation == 0x42 { return }
		if operation != 0x63 { return error('unexpected LDAP relay request') }
		for _ in 0 .. 3 {
			packet, kind := frame(mut backend)!
			frontend.write(packet)!
			if kind == 0x65 { break }
		}
	}
}

fn proxy(args []string) ! {
	mut listener := openssl.new_ssl_listener('127.0.0.1:${args[1]}',
		openssl.SSLConnectConfig{ cert: args[2], cert_key: args[3] }, openssl.SSLListenerOptions{ family: .ip })!
	defer { listener.shutdown() or {} }
	for {
		mut frontend := listener.accept() or { continue }
		relay(mut frontend, '127.0.0.1:${args[0]}') or {}
		frontend.close() or {}
	}
}

struct LookupCase {
	name    string
	host    string = 'localhost'
	trust   string = 'ca.pem'
	base_dn string = base
	account string = 'alice'
	want    string
}

fn exercise(pid int, context voidptr) ! {
	f := unsafe { *(&Fixture(context)) }
	wait_ready(pid, f.front)!
	for item in [LookupCase{ name: 'exact', want: 'Alice.Cert@example.test' },
		LookupCase{ name: 'untrusted-ca', trust: 'wrong.pem' },
		LookupCase{ name: 'wrong-hostname', host: '127.0.0.1' },
		LookupCase{ name: 'wrong-base', base_dn: 'dc=other,dc=test' },
		LookupCase{ name: 'case-folded-uid', account: 'case' },
		LookupCase{ name: 'ambiguous-uid', account: 'duplicate' },
		LookupCase{ name: 'shared-principal', account: 'first' },
		LookupCase{ name: 'multivalued-mail', account: 'multiple' },
		LookupCase{ name: 'missing-mail', account: 'missing' },
		LookupCase{ name: 'not-found', account: 'nobody' }] {
		pem := '${f.work}/${item.trust}'
		result := sourcecommand.capture_full([f.lookup, item.host, f.front.str(), pem, item.base_dn,
			item.account], {
			'LC_ALL': 'C'
		}, 20, 8192, unsafe { nil })!
		os.write_file('${f.results}/${item.name}.log', result.stdout + result.stderr)!
		if item.want == '' {
			if result.status == 0 || result.stdout != '' {
				return error('${item.name} produced a review')
			}
		} else {
			sha := sha256.hexhash(os.read_file(pem)!)
			expected := 'vinix-ssh-directory\t1\nserver\t${item.host}:${f.front}\ntrust-sha256\t${sha}\nbase\t${item.base_dn}\naccount\t${item.account}\nprincipal\t${item.want}\n'
			if result.status != 0 || result.stdout != expected {
				return error('exact directory lookup failed, see ${f.results}/exact.log')
			}
		}
		println('PASS ${item.name}')
	}
	if f.account != '' {
		exercise_reconciliation(f)!
	}
	if f.fleet.len > 0 {
		result := sourcecommand.capture([ ...f.fleet, f.front.str(), f.work + '/ca.pem'],
			os.environ(), 420, 128 * 1024, unsafe { nil })!
		os.write_file(f.results + '/fleet-guest.log', result.stdout + result.stderr)!
		if result.status != 0 || !result.stdout.contains('FLEET DIRECTORY PASS') {
			return error('fleet directory guest qualification failed, see ${f.results}/fleet-guest.log')
		}
		print(result.stdout)
	}
	// The SDK retains and reaps the owned PID after the callback.
	if C.kill(pid, C.SIGTERM) != 0 { return os.error_posix() }
}

fn run_proxy(pid int, context voidptr) ! {
	f := unsafe { *(&Fixture(context)) }
	wait_ready(pid, f.backend)!
	_ = sourcecommand.run_logged_owned([os.executable(), '--tls-relay', f.backend.str(), f.front.str(),
		'${f.work}/server.pem', '${f.work}/server.key'], {}, unsafe { nil }, '${f.results}/relay.log',
		false, f.work, exercise, context, 0.5)!
	if C.kill(pid, C.SIGTERM) != 0 { return os.error_posix() }
}

fn fixture(arguments []string) ! {
	separator := arguments.index('--fleet')
	args := if separator >= 0 { arguments[..separator] } else { arguments }
	fleet := if separator >= 0 { arguments[separator + 1..] } else { []string{} }
	if args.len !in [5, 6] {
		return error('expected DIRECTORY_COMMAND SLAPD SLAPADD SCHEMA_DIR NEW_STATE_DIR [ACCOUNT_COMMAND] [--fleet FLEET_GUEST ARCH KERNEL NETWORK_ROOT FLEET_BINARY FLEET_STATE PORT1 PORT2]')
	}
	lookup, slapd, slapadd, schema, results := os.abs_path(args[0]), os.abs_path(args[1]), os.abs_path(args[2]), os.abs_path(args[3]), os.abs_path(args[4])
	if separator >= 0 && fleet.len != 8 { return error('expected the fleet guest launcher and seven arguments') }
	account := if args.len == 6 { os.abs_path(args[5]) } else { '' }
	os.mkdir(results, mode: 0o700)!
	work := sourcecommand.temporary('vinix-ssh-directory')!
	defer { os.rmdir_all(work) or {} }
	ssl := os.find_abs_path_of_executable('openssl')!
	for label in ['ca', 'wrong'] {
		checked([ssl, 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-subj', '/CN=${label}-fixture',
			'-days', '1', '-addext', 'basicConstraints=critical,CA:TRUE', '-keyout',
			'${work}/${label}.key', '-out', '${work}/${label}.pem'], '${results}/${label}-generate.log')!
	}
	checked([ssl, 'req', '-new', '-newkey', 'rsa:2048', '-nodes', '-subj', '/CN=localhost', '-keyout',
		'${work}/server.key', '-out', '${work}/server.csr'], '${results}/server-request.log')!
	os.write_file('${work}/server.ext', 'subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\nbasicConstraints=critical,CA:FALSE\n')!
	checked([ssl, 'x509', '-req', '-in', '${work}/server.csr', '-CA', '${work}/ca.pem', '-CAkey',
		'${work}/ca.key', '-set_serial', '1', '-days', '1', '-extfile', '${work}/server.ext', '-out',
		'${work}/server.pem'],
		'${results}/server-sign.log')!
	for label in ['ca', 'wrong', 'server'] {
		os.cp('${work}/${label}.pem', '${results}/${label}.pem')!
	}
	mut config := ''
	for name in ['core', 'cosine', 'inetorgperson'] {
		config += 'include "${schema}/${name}.schema"\n'
	}
	os.mkdir('${work}/directory', mode: 0o700)!
	config += 'pidfile "${work}/slapd.pid"\nargsfile "${work}/slapd.args"\ndatabase ldif\nsuffix "${base}"\ndirectory "${work}/directory"\naccess to * by * read\n'
	os.write_file('${work}/slapd.conf', config)!
	os.cp(os.dir(@FILE) + '/entries.ldif', '${work}/entries.ldif')!
	checked([slapadd, '-f', '${work}/slapd.conf', '-l', '${work}/entries.ldif'], '${results}/slapadd.log')!
	// Older slapd builds size their descriptor tables from the soft limit.
	mut limit := C.rlimit{}
	if C.getrlimit(C.RLIMIT_NOFILE, &limit) != 0 { return os.error_posix() }
	if limit.rlim_cur > 1024 {
		limit.rlim_cur = 1024
		if C.setrlimit(C.RLIMIT_NOFILE, &limit) != 0 { return os.error_posix() }
	}
	backend := vacant_port()!
	mut frontend := vacant_port()!
	for frontend == backend { frontend = vacant_port()! }
	fleet_command := if fleet.len > 0 { [os.abs_path(fleet[0]), ...fleet[1..], lookup] } else { []string{} }
	f := Fixture{lookup, account, slapd, work, results, backend, frontend, fleet_command}
	_ = sourcecommand.run_logged_owned([f.slapd, '-d', '1', '-f', '${work}/slapd.conf', '-h',
		'ldap://127.0.0.1:${backend}/'], {}, unsafe { nil }, '${results}/slapd.log', false, work, run_proxy,
		unsafe { &f }, 0.5)!
}

fn main() {
	if os.args.len == 6 && os.args[1] == '--tls-relay' {
		proxy(os.args[2..]) or { panic(err) }
		return
	}
	fixture(os.args[1..]) or {
		eprintln(err.msg())
		exit(1)
	}
}
