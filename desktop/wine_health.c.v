// SPDX-License-Identifier: GPL-2.0-or-later
module main

const hosted_health_interval_ms = i64(10_000)
const hosted_health_deadline_ms = i64(5_000)
const hosted_health_announcement_ms = i64(60_000)

struct HostedHealth {
mut:
	fd       int = -1
	probe_at i64
	deadline i64
	active   bool
	reported bool
}

fn (mut health HostedHealth) close() {
	if health.fd >= 0 { desktop_close(health.fd) }
	health = HostedHealth{}
}

// The bridge sends H once when it can service probes. A P request gets A
// only after an authenticated X server round trip. Keep one request in
// flight, even after reporting a timeout, so late replies remain unambiguous.
fn (mut health HostedHealth) poll(now i64) bool {
	if health.fd < 0 { return false }
	if !health.active || health.deadline != 0 {
		mut byte := u8(0)
		count := C.read(health.fd, unsafe { &byte }, 1)
		if count == 1 {
			if !health.active && byte == `H` {
				health.active = true
				health.probe_at = now
			} else if health.active && byte == `A` {
				health.deadline = 0
				health.reported = false
				health.probe_at = now + hosted_health_interval_ms
			} else {
				health.close()
				return false
			}
		} else if count < 0 && C.errno == C.EINTR {
			return false
		} else if count == 0 || C.errno !in [C.EAGAIN, C.EWOULDBLOCK]! {
			health.close()
			return false
		}
	}
	if !health.active {
		// Older bridges ignore the descriptor. A missing advertisement is
		// never a timeout and needs no polling once this grace period ends.
		if now >= health.probe_at { health.close() }
		return false
	}
	if health.deadline != 0 {
		if !health.reported && now >= health.deadline {
			health.reported = true
			return true
		}
		return false
	}
	if now >= health.probe_at {
		request := u8(`P`)
		if C.send(i32(health.fd), unsafe { &request }, 1, C.MSG_NOSIGNAL) == 1 {
			health.deadline = now + hosted_health_deadline_ms
		} else if C.errno !in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]! {
			health.close()
		}
	}
	return false
}
