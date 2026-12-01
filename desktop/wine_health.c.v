// SPDX-License-Identifier: GPL-2.0-or-later
module main

const hosted_health_interval_ms = i64(10_000)
const hosted_health_deadline_ms = i64(5_000)
const hosted_health_announcement_ms = i64(60_000)
const hosted_client_ping_deadline_ms = 5_000

enum HostedHealthEvent {
	none
	bridge_timeout
	client_timeout
}

struct HostedHealth {
mut:
	fd          int = -1
	probe_at    i64
	deadline    i64
	active      bool
	reported    bool
	client_ping bool
}

fn (mut health HostedHealth) close() {
	if health.fd >= 0 { desktop_close(health.fd) }
	health = HostedHealth{}
}

// The bridge sends H or L once when it can service probes. L additionally
// enables T notifications for an unanswered EWMH client ping. A P request
// gets A only after an authenticated X server round trip. Keep one P in
// flight even after reporting a timeout so a late A remains unambiguous.
fn (mut health HostedHealth) poll(now i64) HostedHealthEvent {
	if health.fd < 0 { return .none }
	if !health.active || health.deadline != 0 || health.client_ping {
		mut byte := u8(0)
		count := C.read(health.fd, unsafe { &byte }, 1)
		if count == 1 {
			if !health.active && byte in [`H`, `L`]! {
				health.active = true
				health.client_ping = byte == `L`
				health.probe_at = now
			} else if health.active && health.deadline != 0 && byte == `A` {
				health.deadline = 0
				health.reported = false
				health.probe_at = now + hosted_health_interval_ms
			} else if health.client_ping && byte == `T` {
				return .client_timeout
			} else {
				health.close()
				return .none
			}
		} else if count < 0 && C.errno == C.EINTR {
			return .none
		} else if count == 0 || C.errno !in [C.EAGAIN, C.EWOULDBLOCK]! {
			health.close()
			return .none
		}
	}
	if !health.active {
		// Older bridges ignore the descriptor. A missing advertisement is
		// never a timeout and needs no polling once this grace period ends.
		if now >= health.probe_at { health.close() }
		return .none
	}
	if health.deadline != 0 {
		if !health.reported && now >= health.deadline {
			health.reported = true
			return .bridge_timeout
		}
		return .none
	}
	if now >= health.probe_at {
		request := u8(`P`)
		if C.send(i32(health.fd), unsafe { &request }, 1, C.MSG_NOSIGNAL) == 1 {
			health.deadline = now + hosted_health_deadline_ms
		} else if C.errno !in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]! {
			health.close()
		}
	}
	return .none
}
