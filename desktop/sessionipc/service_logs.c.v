// SPDX-License-Identifier: GPL-2.0-or-later
module sessionipc

import desktop.sessioncore
import desktop.sessionruntime

pub fn service_logs(name string, lines int) !string {
	if !sessioncore.identifier(name) || lines < 1 || lines > sessioncore.service_log_lines {
		return error('expected a service name and 1 to 200 lines')
	}
	directory := session_runtime_directory()
	defer { unsafe { directory.free() } }
	if !sessionruntime.existing_private_directory(directory) {
		return error('session services unavailable')
	}
	fd := session_connect_at(directory) or { return error('session services unavailable') }
	defer { desktop_close(fd) }
	peer := session_peer(fd) or { return error('cannot authenticate the session broker') }
	if peer.pid <= 0 { return error('cannot authenticate the session broker') }
	count := lines.str()
	defer { unsafe { count.free() } }
	args := [name, count]
	defer { unsafe { (&array(&args)).free() } }
	request := session_command('service.logs', args)
	defer { unsafe { request.free() } }
	if !session_send_message(fd, request) { return error('could not request the service log') }
	reply := session_receive_timeout(fd, 300)!
	defer { unsafe { reply.free() } }
	header := sessioncore.service_log_header
	if !reply.starts_with(header) || reply.len > header.len + sessioncore.service_log_omitted.len
		+ sessioncore.service_log_bytes * 4 {
		return error('service log unavailable or rejected by the session broker')
	}
	for i in header.len .. reply.len {
		if !sessioncore.service_log_printable(reply[i]) {
			return error('invalid service log reply')
		}
	}
	return unsafe { tos(&reply.str[header.len], reply.len - header.len).clone() }
}
