// SPDX-License-Identifier: GPL-2.0-or-later
module networkdns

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
fn C.linkat(int, &char, int, &char, int) int
fn C.renameat(int, &char, int, &char) int
fn C.unlinkat(int, &char, int) int

const dhcp_file = '.vinix-dhcp-resolv.conf'
const active_file = 'resolv.conf'

fn numeric_address(address string) !string {
	if address.len == 0 || address.len > 45 {
		return error('expected a numeric IPv4 or IPv6 nameserver address')
	}
	for byte in address {
		if !(byte >= `0` && byte <= `9`) && !(byte >= `a` && byte <= `f`)
			&& !(byte >= `A` && byte <= `F`) && byte != `:` && byte != `.` {
			return error('expected a numeric IPv4 or IPv6 nameserver address')
		}
	}
	family := if address.contains(':') { C.AF_INET6 } else { C.AF_INET }
	mut octets := [16]u8{}
	mut canonical := [46]u8{}
	if C.inet_pton(family, &char(address.str), &octets[0]) != 1
		|| C.inet_ntop(family, &octets[0], &char(&canonical[0]), canonical.len) == unsafe { nil } {
		return error('expected a numeric IPv4 or IPv6 nameserver address')
	}
	return unsafe { cstring_to_vstring(&char(&canonical[0])) }
}

struct Store {
	directory string = '/etc'
	owner     u32
}

fn (store Store) open() !int {
	fd := C.open(store.directory.str, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 { return error('cannot open the resolver directory') }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_uid != store.owner || info.st_mode & 0o022 != 0 {
		C.close(fd)
		return error('resolver directory must be controlled by its owner')
	}
	return fd
}

fn (store Store) regular(fd int, permissions u32, limit int) !C.stat {
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_uid != store.owner || info.st_nlink == 0
		|| u32(info.st_mode) & 0o177777 != 0o100000 | permissions || info.st_size < 0
		|| info.st_size > limit {
		return error('resolver file must be a bounded regular file with expected owner and mode')
	}
	return info
}

fn (store Store) read(directory int, name string) !ResolverFile {
	fd := C.openat(directory, &char(name.str), C.O_RDONLY | C.O_NONBLOCK | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 {
		if name == dhcp_file { return error('DHCP resolver is not published yet') }
		return error('cannot read the active resolver')
	}
	defer { C.close(fd) }
	info := store.regular(fd, 0o644, resolver_limit)!
	mut buffer := [resolver_limit + 1]u8{}
	mut read := 0
	for read < buffer.len {
		count := C.read(fd, unsafe { &buffer[read] }, uint(buffer.len - read))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('cannot read resolver file') }
		if count == 0 {
			return ResolverFile{u64(info.st_dev), u64(info.st_ino), unsafe { tos(&buffer[0], read).clone() }}
		}
		read += count
	}
	return error('resolver file exceeds the size limit')
}

fn (store Store) lock_writer(directory int) !int {
	fd := C.openat(directory, c'.vinix-managed-dns.lock', C.O_RDWR | C.O_CREAT | C.O_NONBLOCK |
		C.O_NOFOLLOW | C.O_CLOEXEC, 0o600)
	if fd < 0 { return error('cannot open the managed resolver lock') }
	info := store.regular(fd, 0o600, 0) or {
		C.close(fd)
		return err
	}
	if info.st_nlink != 1 || C.flock(fd, C.LOCK_EX | C.LOCK_NB) != 0 {
		C.close(fd)
		return error('cannot lock the managed resolver file')
	}
	return fd
}

fn write_static(fd int, content string) ! {
	mut written := 0
	for written < content.len {
		count := C.write(fd, unsafe { &content.str[written] }, uint(content.len - written))
		if count < 0 && C.errno == C.EINTR { continue }
		if count <= 0 { return error('cannot write the static resolver file') }
		written += count
	}
	if C.fchmod(fd, 0o644) != 0 || C.fsync(fd) != 0 {
		return error('cannot sync the static resolver file')
	}
}

fn (store Store) apply(fingerprint string, addresses ?string) ! {
	directory := store.open()!
	defer { C.close(directory) }
	held := store.lock_writer(directory)!
	defer { C.close(held) }
	automatic := store.read(directory, dhcp_file)!
	current := store.read(directory, active_file)!
	change := plan_resolver(current, automatic, addresses)!
	if change.fingerprint != fingerprint {
		return error('resolver changed; review the requested profile again')
	}
	if (change.after.manual && current.content == change.after.content())
		|| (!change.after.manual && current.same_node(automatic)) {
		return
	}
	temporary := '.vinix-managed-dns-' + rand.bytes(16)!.hex()
	mut created := false
	defer {
		if created { C.unlinkat(directory, &char(temporary.str), 0) }
	}
	if change.after.manual {
		fd := C.openat(directory, &char(temporary.str), C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_NOFOLLOW | C.O_CLOEXEC, 0o600)
		if fd < 0 { return error('cannot create the static resolver file') }
		defer { C.close(fd) }
		created = true
		write_static(fd, change.after.content())!
	} else {
		if C.linkat(directory, c'.vinix-dhcp-resolv.conf', directory, &char(temporary.str), 0) != 0 {
			return error('cannot link the DHCP resolver')
		}
		created = true
		selected := store.read(directory, temporary)!
		if !selected.same_node(automatic) { return error('DHCP source changed during application') }
	}
	confirmed := store.read(directory, active_file)!
	if !confirmed.same_node(current) || confirmed.content != current.content {
		return error('resolver changed during application; review the requested profile again')
	}
	if C.renameat(directory, &char(temporary.str), directory, c'resolv.conf') != 0 {
		return error('cannot publish the resolver file')
	}
	created = false
	if C.fsync(directory) != 0 {
		return error('resolver changed but syncing its directory failed; verify the result')
	}
}

pub fn status() !string {
	store := Store{}
	directory := store.open()!
	defer { C.close(directory) }
	return parse_resolver(store.read(directory, active_file)!.content)!.text()
}

pub fn review(addresses ?string) !string {
	store := Store{}
	directory := store.open()!
	defer { C.close(directory) }
	return plan_resolver(store.read(directory, active_file)!, store.read(directory, dhcp_file)!, addresses)!.text()
}

pub fn apply(fingerprint string, addresses ?string) ! {
	if os.geteuid() != 0 { return error('only root may apply a managed resolver review') }
	Store{}.apply(fingerprint, addresses)!
}
