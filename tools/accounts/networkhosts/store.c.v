// SPDX-License-Identifier: GPL-2.0-or-later
module networkhosts

import crypto.rand
import os

#include <arpa/inet.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.inet_pton(i32, &char, voidptr) i32
fn C.inet_ntop(i32, voidptr, &char, i32) &char
fn C.openat(int, &char, int, ...int) int
fn C.fstat(int, &C.stat) int
fn C.fsync(int) int
fn C.fchmod(int, u32) int
fn C.flock(int, int) int
fn C.renameat(int, &char, int, &char) int
fn C.unlinkat(int, &char, int) int

fn canonical_address(address string) !string {
	if address == '' || address.len > 45 || address.contains('\x00') {
		return error('expected a numeric IPv4 or IPv6 address')
	}
	family := if address.contains(':') { C.AF_INET6 } else { C.AF_INET }
	mut octets := [16]u8{}
	mut canonical := [46]u8{}
	if C.inet_pton(family, &char(address.str), &octets[0]) != 1
		|| C.inet_ntop(family, &octets[0], &char(&canonical[0]), canonical.len) == unsafe { nil } {
		return error('expected a numeric IPv4 or IPv6 address')
	}
	return unsafe { cstring_to_vstring(&char(&canonical[0])) }
}

// The production entry point always uses /etc and UID 0. The separate
// constructor allows host tests to exercise the same descriptor checks.
struct Store {
	directory string = '/etc'
	owner     u32
}

fn (store Store) open() !int {
	fd := C.open(store.directory.str, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 { return error('cannot open the hosts directory') }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_uid != store.owner || info.st_mode & 0o022 != 0 {
		C.close(fd)
		return error('hosts directory must be controlled by its owner')
	}
	return fd
}

fn (store Store) regular(fd int, limit int, permissions u32) bool {
	mut info := C.stat{}
	return C.fstat(fd, &info) == 0 && info.st_uid == store.owner && info.st_nlink == 1
		&& u32(info.st_mode) & 0o177777 == 0o100000 | permissions && info.st_size >= 0
		&& info.st_size <= limit
}

fn (store Store) current(directory int) !string {
	fd := C.openat(directory, c'hosts', C.O_RDONLY | C.O_NONBLOCK | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 {
		if C.errno == C.ENOENT { return '' }
		return error('cannot read /etc/hosts')
	}
	defer { C.close(fd) }
	if !store.regular(fd, file_limit, 0o644) {
		return error('/etc/hosts must be a root-owned regular file with mode 0644')
	}
	mut buffer := []u8{len: file_limit + 1}
	mut read := 0
	for read < buffer.len {
		count := C.read(fd, unsafe { &buffer[read] }, uint(buffer.len - read))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('cannot read /etc/hosts') }
		if count == 0 { return buffer[..read].bytestr() }
		read += count
	}
	return error('/etc/hosts exceeds the size limit')
}

fn (store Store) inspect() !string {
	dir := store.open()!
	defer { C.close(dir) }
	return store.current(dir)
}

fn (store Store) apply(fingerprint string, host string, address string) ! {
	dir := store.open()!
	defer { C.close(dir) }
	held := C.openat(dir, c'.vinix-managed-hosts.lock', C.O_RDWR | C.O_CREAT | C.O_NONBLOCK |
		C.O_NOFOLLOW | C.O_CLOEXEC, 0o600)
	if held < 0 { return error('cannot open the managed hosts lock') }
	defer { C.close(held) }
	if !store.regular(held, 0, 0o600) || C.flock(held, C.LOCK_EX | C.LOCK_NB) != 0 {
		return error('cannot lock the managed hosts file')
	}
	current := store.current(dir)!
	change := plan(current, host, address)!
	if fingerprint != change.fingerprint {
		return error('hosts review changed; review the requested operation again')
	}
	if current == change.content { return }
	temporary := '.vinix-managed-hosts-' + rand.bytes(16)!.hex()
	fd := C.openat(dir, &char(temporary.str), C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_NOFOLLOW | C.O_CLOEXEC, 0o600)
	if fd < 0 { return error('cannot create temporary hosts file') }
	defer {
		C.close(fd)
		C.unlinkat(dir, &char(temporary.str), 0)
	}
	mut written := 0
	for written < change.content.len {
		count := C.write(fd, unsafe { &change.content.str[written] }, uint(change.content.len - written))
		if count < 0 && C.errno == C.EINTR { continue }
		if count <= 0 { return error('cannot write temporary hosts file') }
		written += count
	}
	if C.fchmod(fd, 0o644) != 0 || C.fsync(fd) != 0 {
		return error('cannot sync temporary hosts file')
	}
	if store.current(dir)! != current {
		return error('hosts file changed; review the requested operation again')
	}
	if C.renameat(dir, &char(temporary.str), dir, c'hosts') != 0 {
		return error('cannot publish hosts file')
	}
	if C.fsync(dir) != 0 {
		return error('hosts file was updated but syncing its directory failed; verify the result')
	}
}

pub fn list() !string {
	profile := parse(Store{}.inspect()!)!
	mut result := ['vinix-hosts\t1']
	for entry in profile.entries { result << 'host\t${entry.host}\t${entry.address}' }
	return result.join('\n') + '\n'
}

pub fn review(host string, address string) !Review {
	return plan(Store{}.inspect()!, host, address)
}

pub fn apply(fingerprint string, host string, address string) ! {
	if os.geteuid() != 0 { return error('only root may apply a managed hosts review') }
	Store{}.apply(fingerprint, host, address)!
}
