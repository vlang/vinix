// SPDX-License-Identifier: GPL-2.0-or-later
module sessionipc

import desktop.sessionruntime

pub enum DesktopHealth {
	unavailable
	starting
	responsive
	stalled
}

// Query the caller's own running broker over its public read-only interface.
// A missing broker, transport failure or older wire protocol is unavailable.
pub fn desktop_health() DesktopHealth {
	directory := session_runtime_directory()
	defer { unsafe { directory.free() } }
	if !sessionruntime.existing_private_directory(directory) { return .unavailable }
	fd := session_connect_at(directory) or { return .unavailable }
	defer { desktop_close(fd) }
	peer := session_peer(fd) or { return .unavailable }
	if peer.pid <= 0 || !session_send_message(fd, 'desktop.health') { return .unavailable }
	reply := session_receive_timeout(fd, 300) or {
		session_discard_error(err)
		return .unavailable
	}
	defer { unsafe { reply.free() } }
	return match reply {
		'starting' { .starting }
		'responsive' { .responsive }
		'stalled' { .stalled }
		else { .unavailable }
	}
}
