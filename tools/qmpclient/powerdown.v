// SPDX-License-Identifier: GPL-2.0-or-later
module qmpclient

import json2

// Use a fresh monitor and wait on the same connection that sent the power
// button request. A reset, host quit, or loss of the connection is insufficient.
pub fn (mut monitor Monitor) powerdown() ! {
	if monitor.deadline == 0 { return error('QMP powerdown requires a deadline') }
	monitor.sequence++
	id := json2.Any('vinix-${monitor.sequence}')
	monitor.send({'execute': json2.Any('system_powerdown'), 'id': id})!
	mut acknowledged := false
	mut shutdown := false
	for !acknowledged || !shutdown {
		reply := monitor.line()!
		if event := reply['event'] {
			if event == json2.Any('RESET') { return error('guest reset during shutdown') }
			if event == json2.Any('SHUTDOWN') {
				data := (reply['data'] or { json2.Null{} }).as_map()
				if (data['guest'] or { json2.Null{} }) != json2.Any(true)
					|| (data['reason'] or { json2.Null{} }) != json2.Any('guest-shutdown') {
					return error('QEMU did not report a guest-initiated shutdown')
				}
				shutdown = true
			}
			continue
		}
		if value := reply['error'] {
			if 'id' !in reply || reply['id']! == id { return error(json2.encode(value)) }
		}
		if (reply['id'] or { json2.Null{} }) == id {
			if 'return' !in reply { return error('QMP powerdown response has no result') }
			acknowledged = true
		}
	}
}
