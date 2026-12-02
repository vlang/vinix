// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import json2
import os

fn test_live_health_binds_a_sample_to_its_request_and_boot() ! {
	mut window := LiveWindow{ boot_id: 'current', challenge: 'fresh' }
	for sample in [diagnosticlog.DesktopHealthReceipt{1, 'replayed', 'current', 'responsive'},
		diagnosticlog.DesktopHealthReceipt{1, 'fresh', 'previous', 'responsive'}] {
		window.record(json2.encode(sample), '') or {
			assert err.msg().contains('challenge or boot UUID')
			continue
		}
		assert false, 'accepted a reply from another request or boot'
	}
	assert window.samples.len == 0
}

fn test_live_health_records_an_observed_failure_and_rejects_duplicate_reply() ! {
	path := os.join_path(os.temp_dir(), 'vinix-live-sample-${os.getpid()}.json')
	defer { os.rm(path) or {} }
	mut window := LiveWindow{ boot_id: 'current', challenge: 'fresh' }
	first := json2.encode(diagnosticlog.DesktopHealthReceipt{1, 'fresh', 'current', 'responsive'})
	window.record(first, path)!
	mut refused := false
	window.record(first, path) or { refused = err.msg() == 'unexpected live health reply' }
	assert refused
	assert window.samples.len == 1
	assert window.next_ms == window.samples[0].observed_ms + live_spacing_ms
	window.challenge = 'new'
	second := diagnosticlog.DesktopHealthReceipt{1, 'new', 'current', 'stalled'}
	window.record(json2.encode(second), path) or {
		assert err.msg() == 'live desktop health reported stalled'
		retained := json2.decode[[]TimedLiveSample](os.read_file(path)!)!
		assert retained.len == 2 && retained.last().sample == second
		return
	}
	assert false, 'counted a stall as a healthy sample'
}
