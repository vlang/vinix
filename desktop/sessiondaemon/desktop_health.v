// SPDX-License-Identifier: GPL-2.0-or-later
module sessiondaemon

import desktop.sessionipc

const desktop_poll_deadline_ms = i64(5000)

fn (daemon &SessionDaemon) desktop_health(now i64) sessionipc.DesktopHealth {
	if daemon.stop || daemon.desktop_started_ms <= 0 || now < daemon.desktop_started_ms
		|| now < daemon.desktop_polled_ms {
		return .unavailable
	}
	if daemon.desktop_polled_ms == 0 {
		return if now - daemon.desktop_started_ms < desktop_poll_deadline_ms {
			.starting
		} else {
			.stalled
		}
	}
	return if now - daemon.desktop_polled_ms < desktop_poll_deadline_ms {
		.responsive
	} else {
		.stalled
	}
}

fn session_handle_desktop_health(mut daemon SessionDaemon, mut _ SessionRequest) !string {
	return daemon.desktop_health(sessionipc.monotonic_millis()).str().clone()
}
