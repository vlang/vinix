// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import desktop.sessiondaemon
import desktop.sessioncore
import desktop.sessionipc
import json2
import os

fn desktop_health_receipt(challenge string) !sessionipc.DesktopHealth {
	if !diagnosticlog.valid_health_challenge(challenge) {
		return error('expected a 64-digit lowercase hexadecimal desktop health challenge')
	}
	boot_id := diagnosticlog.current_boot_id()!
	health := sessionipc.desktop_health()
	println(json2.encode(diagnosticlog.DesktopHealthReceipt{1, challenge, boot_id, health.str()}))
	return health
}

fn main() {
	if os.args.len >= 2 && os.args[1] == '--service-logs' {
		if os.args.len != 4 {
			eprintln('usage: vinix-session --service-logs NAME LINES')
			exit(2)
		}
		lines := sessioncore.number(os.args[3], 1, sessioncore.service_log_lines) or {
			eprintln('vinix-session: expected 1 to 200 log lines')
			exit(2)
		}
		log := sessionipc.service_logs(os.args[2], int(lines)) or {
			eprintln('vinix-session: ${err}')
			exit(1)
		}
		print(log)
		unsafe { log.free() }
		return
	}
	if os.args.len >= 2 && os.args[1] == '--desktop-health' {
		if os.args.len != 2 {
			eprintln('usage: vinix-session --desktop-health')
			exit(2)
		}
		health := sessionipc.desktop_health()
		println('{"version":1,"state":"${health}"}')
		if health != .responsive { exit(1) }
		return
	}
	if os.args.len >= 2 && os.args[1] == '--desktop-health-receipt' {
		if os.args.len != 3 {
			eprintln('usage: vinix-session --desktop-health-receipt CHALLENGE')
			exit(2)
		}
		health := desktop_health_receipt(os.args[2]) or {
			eprintln('vinix-session: ${err}')
			exit(2)
		}
		if health != .responsive { exit(1) }
		return
	}
	if os.args.len >= 2 && os.args[1] == '--authorized-service-control' {
		if os.args.len != 4 {
			eprintln('vinix-session: expected a service operation and name')
			exit(2)
		}
		uid := sessioncore.number(os.getenv('VINIX_AUTH_UID'), 1, 4294967294) or {
			eprintln('vinix-session: expected an authenticated ordinary account')
			exit(1)
		}
		sessionipc.session_authorized_service(u32(uid), os.args[2], os.args[3]) or {
			eprintln('vinix-session: ${err}')
			exit(1)
		}
		println('ok')
		return
	}
	if os.args.len >= 3 && os.args[1] == '--session-control' {
		reply := sessionipc.session_call(os.args[2], os.args[3..]) or {
			eprintln(err)
			exit(1)
		}
		println(reply)
		unsafe { reply.free() }
		return
	}
	mut home := '/root'
	mut control := -1
	for arg in os.args[1..] {
		if arg.starts_with('--session-home=') {
			home = arg['--session-home='.len..]
		} else if arg.starts_with('--session-control-fd=') {
			control = int(sessioncore.number(arg['--session-control-fd='.len..], 3, 2147483647)!)
		} else if arg != '--session-services' {
			eprintln('Usage: vinix-session [--session-home=PATH] --session-control-fd=FD')
			exit(2)
		}
	}
	if !home.starts_with('/') {
		eprintln('session home must be absolute')
		exit(2)
	}
	if sessionipc.session_control_peer(control) == none {
		eprintln('vinix-session: an inherited compositor connection is required')
		exit(2)
	}
	sessiondaemon.run(home, control)
}
