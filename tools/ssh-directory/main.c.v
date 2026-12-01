// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import crypto.sha256
import encoding.utf8
import net
import net.openssl
import os
import time

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.fstat(int, &C.stat) int

const usage = 'Usage\n  vinix-ssh-directory HOST PORT TRUST_PEM BASE_DN ACCOUNT\n'
const ca_limit = 128 * 1024
const wire_timeout = 10 * time.second

struct Review {
	account   string
	principal string
}

fn valid_host(host string) bool {
	if host.len == 0 || host.len > 253 { return false }
	for label in host.split('.') {
		if label.len == 0 || label.len > 63 || label[0] == `-` || label[label.len - 1] == `-` {
			return false
		}
		for b in label {
			if !((b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || (b >= `0` && b <= `9`) || b == `-`) {
				return false
			}
		}
	}
	return true
}

fn directory_port(text string) !int {
	if text.len == 0 || text.len > 5 || text.bytes().any(it < `0` || it > `9`) {
		return error('invalid LDAP TCP port')
	}
	port := text.int()
	if port < 1 || port > 65535 { return error('invalid LDAP TCP port') }
	return port
}

fn valid_base(base string) bool {
	return base.len > 0 && base.len <= 512 && utf8.validate_str(base)
		&& !base.bytes().any(it < 32 || it == 127)
}

fn read_trust(path string) !string {
	fd := C.open(path.str, C.O_RDONLY | C.O_NONBLOCK | C.O_CLOEXEC | C.O_NOFOLLOW)
	if fd < 0 { return error('cannot open the LDAP trust bundle') }
	defer { C.close(fd) }
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 || info.st_mode & C.S_IFMT != C.S_IFREG
		|| info.st_size < 1 || info.st_size > ca_limit {
		return error('LDAP trust bundle must be a bounded regular PEM file')
	}
	mut data := []u8{len: ca_limit + 1}
	mut used := 0
	for used < data.len {
		count := C.read(fd, unsafe { &data[used] }, uint(data.len - used))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('cannot read the LDAP trust bundle') }
		if count == 0 { break }
		used += int(count)
	}
	if used == 0 || used > ca_limit { return error('LDAP trust bundle is empty or too large') }
	return data[..used].bytestr()
}

fn lookup(host string, port int, pem string, base string, account string) !Review {
	mut tcp := net.dial_tcp('${host}:${port}')!
	defer { tcp.close() or {} }
	tcp.set_read_timeout(wire_timeout)
	mut ssl := openssl.new_ssl_conn(validate: true, verify: pem, in_memory_verification: true)!
	defer { ssl.close() or {} }
	ssl.connect(mut tcp, host)!
	ssl.set_read_deadline(time.now().add(wire_timeout))
	return exchange(mut ssl, base, account)
}

fn run(args []string) ! {
	if args.len == 0 || args == ['--help'] || args == ['help'] {
		print(usage)
		return
	}
	if args.len != 5 { return error(usage) }
	host, port, trust, base, account := args[0], directory_port(args[1])!, args[2], args[3], args[4]
	if !valid_host(host) { return error('expected a DNS name or IPv4 address for the LDAP server') }
	if !valid_base(base) { return error('invalid LDAP search base') }
	if !accountcore.valid_name(account) { return error('invalid Vinix account name') }
	pem := read_trust(trust)!
	review := lookup(host, port, pem, base, account)!
	println('vinix-ssh-directory\t1\nserver\t${host}:${port}\ntrust-sha256\t${sha256.hexhash(pem)}\nbase\t${base}\naccount\t${review.account}\nprincipal\t${review.principal}')
}

fn main() {
	run(os.args[1..]) or {
		eprintln('vinix-ssh-directory: ${err.msg()}')
		exit(1)
	}
}
