// SPDX-License-Identifier: GPL-2.0-or-later
module sessiondaemon

import desktop.sessioncore

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.fstatat(int, &char, &C.stat, int) int
fn C.pread(int, voidptr, uint, i64) int

const service_log_directory = '.vinix-service-logs'
const service_log_hex = '0123456789abcdef'

fn same_service_log_node(before &C.stat, after &C.stat) bool {
	return before.st_dev == after.st_dev && before.st_ino == after.st_ino
		&& before.st_uid == after.st_uid && before.st_mode == after.st_mode
}

fn service_log_tail(home string, name string, lines int) !string {
	uid := u32(C.getuid())
	if uid != u32(C.geteuid()) || !home.starts_with('/') || home == '/' {
		return error('unsafe session home for service logs')
	}
	directory_flags := C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC
	parent := C.open(&char(home.str), directory_flags, 0)
	if parent < 0 { return error('session home is unavailable') }
	defer { C.close(parent) }
	mut home_info := C.stat{}
	if C.fstat(parent, unsafe { &home_info }) != 0 || u32(home_info.st_uid) != uid
		|| u32(home_info.st_mode) & 0o022 != 0 {
		return error('unsafe session home for service logs')
	}
	dir := C.openat(parent, c'.vinix-service-logs', directory_flags)
	if dir < 0 { return error('service log directory is unavailable') }
	defer { C.close(dir) }
	mut dir_info := C.stat{}
	if C.fstat(dir, unsafe { &dir_info }) != 0 || u32(dir_info.st_uid) != uid
		|| u32(dir_info.st_mode) & 0o077 != 0 {
		return error('unsafe service log directory')
	}
	leaf := name + '.log'
	defer { unsafe { leaf.free() } }
	mut info := C.stat{}
	if C.fstatat(dir, &char(leaf.str), unsafe { &info }, C.AT_SYMLINK_NOFOLLOW) != 0 {
		return error('service log is unavailable')
	}
	if u32(info.st_mode) & (u32(C.S_IFMT) | 0o077) != u32(C.S_IFREG)
		|| u32(info.st_uid) != uid || info.st_nlink != 1 || info.st_size < 0 {
		return error('unsafe service log')
	}
	fd := C.openat(dir, &char(leaf.str), C.O_RDONLY | C.O_NOFOLLOW | C.O_NONBLOCK
		| C.O_NOCTTY | C.O_CLOEXEC)
	if fd < 0 { return error('service log is unavailable') }
	defer { C.close(fd) }
	mut opened := C.stat{}
	if C.fstat(fd, unsafe { &opened }) != 0 || !same_service_log_node(&info, &opened)
		|| opened.st_nlink != 1 || opened.st_size < 0 {
		return error('service log changed before reading')
	}
	// Use a fixed end offset so appends cannot extend the read.
	count := if opened.st_size > sessioncore.service_log_bytes {
		sessioncore.service_log_bytes
	} else {
		int(opened.st_size)
	}
	start := opened.st_size - count
	mut bytes := []u8{len: count}
	defer { unsafe { bytes.free() } }
	if count > 0 && C.pread(fd, bytes.data, uint(count), start) != count {
		return error('service log changed while reading')
	}
	mut current := C.stat{}
	if C.lstat(&char(home.str), unsafe { &current }) != 0
		|| !same_service_log_node(&home_info, &current)
		|| C.fstatat(parent, &char(service_log_directory.str), unsafe { &current }, C.AT_SYMLINK_NOFOLLOW) != 0
		|| !same_service_log_node(&dir_info, &current)
		|| C.fstatat(dir, &char(leaf.str), unsafe { &current }, C.AT_SYMLINK_NOFOLLOW) != 0
		|| !same_service_log_node(&opened, &current) || current.st_nlink != 1
		|| current.st_size < opened.st_size {
		return error('service log changed while reading')
	}
	return format_service_log(bytes, lines, start > 0)
}

fn format_service_log(bytes []u8, lines int, cropped bool) string {
	mut cursor := bytes.len
	if cursor > 0 && bytes[cursor - 1] == `\n` { cursor-- }
	mut remaining := lines
	mut first := 0
	for cursor > 0 {
		cursor--
		if bytes[cursor] != `\n` { continue }
		remaining--
		if remaining == 0 {
			first = cursor + 1
			break
		}
	}
	mut result := []u8{cap: sessioncore.service_log_header.len + sessioncore.service_log_omitted.len
		+ (bytes.len - first) * 4}
	defer { unsafe { result.free() } }
	for byte in sessioncore.service_log_header { result << byte }
	if cropped && first == 0 {
		for byte in sessioncore.service_log_omitted { result << byte }
	}
	for i in first .. bytes.len {
		byte := bytes[i]
		if sessioncore.service_log_printable(byte) {
			result << byte
		} else {
			result << `\\`
			result << `x`
			result << service_log_hex[int(byte >> 4)]
			result << service_log_hex[int(byte & 15)]
		}
	}
	return unsafe { tos(result.data, result.len).clone() }
}

fn session_handle_service_logs(mut daemon SessionDaemon, mut request SessionRequest) !string {
	name := request.message.fields[1].str()
	lines := int(sessioncore.number(request.message.fields[2].str(), 1, sessioncore.service_log_lines)!)
	if !sessioncore.identifier(name) { return error('invalid service name') }
	for i in 0 .. daemon.supervisor.count {
		if daemon.supervisor.services[i].name.str() == name {
			return service_log_tail(daemon.home, name, lines)
		}
	}
	return error('service is not registered with the session')
}
