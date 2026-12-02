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

const usage = 'Usage\n  vinix-ssh-directory HOST PORT TRUST_PEM BASE_DN ACCOUNT\n  vinix-ssh-directory --reconcile HOST PORT TRUST_PEM BASE_DN < ENROLLMENT.tsv\n  vinix-ssh-directory --reconcile-batch HOST PORT TRUST_PEM BASE_DN < ENROLLMENTS.tsv\n  vinix-ssh-directory --select-review ACCOUNT < BATCH.tsv\n  vinix-ssh-directory --review-fleet INVENTORY NEW_RECEIPT_DIR AUTHORITY HOST PORT TRUST_PEM BASE_DN HOST_ALIAS [HOST_ALIAS ...]\n  vinix-ssh-directory --inspect-fleet RECEIPT_DIR\n  vinix-ssh-directory --compare-fleet PREVIOUS_RECEIPT_DIR PREVIOUS_SHA256 CURRENT_RECEIPT_DIR CURRENT_SHA256\n  vinix-ssh-directory --select-fleet-review INVENTORY RECEIPT_DIR SHA256 HOST_ALIAS ACCOUNT\n'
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

fn lookup(host string, port int, pem string, base string, account string, enrolled_principal string) !(bool, Review) {
	mut tcp := net.dial_tcp('${host}:${port}')!
	defer { tcp.close() or {} }
	tcp.set_read_timeout(wire_timeout)
	mut ssl := openssl.new_ssl_conn(validate: true, verify: pem, in_memory_verification: true)!
	defer { ssl.close() or {} }
	ssl.connect(mut tcp, host)!
	ssl.set_read_deadline(time.now().add(wire_timeout))
	return exchange(mut ssl, base, account, enrolled_principal)
}

struct Directory {
	host   string
	port   int
	pem    string
	source accountcore.SshDirectorySource
}

fn (directory Directory) reconcile(snapshot accountcore.SshEnrollmentSnapshot) !accountcore.SshDirectoryReview {
	if !accountcore.valid_ssh_directory_principal(snapshot.principal) {
		return error('enrollment principal must be a valid directory mail value')
	}
	found, mapping := lookup(directory.host, directory.port, directory.pem, directory.source.base,
		snapshot.account, snapshot.principal)!
	result := if !found { 'absent' } else if mapping.principal == snapshot.principal { 'match' } else { 'drift' }
	return accountcore.SshDirectoryReview{
		source:    directory.source
		result:    result
		principal: if found { mapping.principal } else { '-' }
		snapshot:  snapshot
	}
}

fn directory_settings(args []string) !Directory {
	host, port, trust, base := args[0], directory_port(args[1])!, args[2], args[3]
	if !valid_host(host) { return error('expected a DNS name or IPv4 address for the LDAP server') }
	if !valid_base(base) { return error('invalid LDAP search base') }
	pem := read_trust(trust)!
	source := accountcore.SshDirectorySource{
		server:       '${host}:${port}'
		trust_digest: sha256.hexhash(pem)
		base:         base
	}
	return Directory{host, port, pem, source}
}

fn run(arguments []string) ! {
	if arguments.len == 0 || arguments == ['--help'] || arguments == ['help'] {
		print(usage)
		return
	}
	match arguments[0] {
		'--review-fleet' {
			if arguments.len < 9 { return error(usage) }
			return review_fleet(arguments[1..])
		}
		'--inspect-fleet' {
			if arguments.len != 2 { return error(usage) }
			return inspect_fleet(arguments[1])
		}
		'--compare-fleet' {
			if arguments.len != 5 { return error(usage) }
			print(compare_fleet(arguments[1..])!)
			return
		}
		'--select-fleet-review' {
			if arguments.len != 6 { return error(usage) }
			return select_fleet_review(arguments[1..])
		}
		'--select-review' {
			if arguments.len != 2 || !accountcore.valid_name(arguments[1]) { return error(usage) }
			print(select_review(accountcore.read_ssh_reconciliation_batch_fd(0)!, arguments[1])!)
			return
		}
		else {}
	}
	batch := arguments[0] == '--reconcile-batch'
	reconcile := batch || arguments[0] == '--reconcile'
	args := if reconcile { arguments[1..] } else { arguments }
	if args.len != (if reconcile { 4 } else { 5 }) { return error(usage) }
	directory := directory_settings(args[..4])!
	if batch {
		snapshots := parse_snapshot_batch(accountcore.read_ssh_reconciliation_batch_fd(0)!)!
		print(review_batch(directory, snapshots)!)
		return
	}
	if reconcile {
		snapshot := accountcore.parse_ssh_enrollment_snapshot(accountcore.read_ssh_reconciliation_fd(0)!)!
		print(directory.reconcile(snapshot)!.encode())
		return
	}
	account := args[4]
	if !accountcore.valid_name(account) { return error('invalid Vinix account name') }
	found, review := lookup(directory.host, directory.port, directory.pem, directory.source.base, account, '')!
	if !found { return error('directory match not found') }
	println('vinix-ssh-directory\t1\n${directory.source.encode()}\naccount\t${review.account}\nprincipal\t${review.principal}')
}

fn main() {
	run(os.args[1..]) or {
		eprintln('vinix-ssh-directory: ${err.msg()}')
		exit(1)
	}
}
