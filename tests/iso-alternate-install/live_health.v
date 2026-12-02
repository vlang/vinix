// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.rand
import desktop.diagnosticlog
import hwhost
import json2
import net.unix
import os

const live_ready = 'INSTALLED LIVE READY'
const live_prefix = 'INSTALLED LIVE SAMPLE '
const live_samples = 3
const live_spacing_ms = i64(3000)

struct TimedLiveSample {
	request_ms  i64
	observed_ms i64
	sample      diagnosticlog.DesktopHealthReceipt
}

struct LiveWindow {
mut:
	boot_id    string
	announced  bool
	challenge  string
	request_ms i64
	next_ms    i64
	samples    []TimedLiveSample
}

fn (mut window LiveWindow) request(mut serial unix.StreamConn) ! {
	if !window.announced || window.challenge != '' || hwhost.now_ms() < window.next_ms { return }
	window.challenge = rand.bytes(32)!.hex()
	request := window.challenge + '\n'
	window.request_ms = hwhost.now_ms()
	if serial.write_string(request)! != request.len { return error('partial live health challenge') }
}

fn (mut window LiveWindow) record(text string, path string) ! {
	if window.challenge == '' || text.len > 256 { return error('unexpected live health reply') }
	sample := json2.decode[diagnosticlog.DesktopHealthReceipt](text)!
	if sample.format != 1 { return error('unknown live desktop health receipt format') }
	if sample.challenge != window.challenge || sample.boot_id != window.boot_id {
		return error('live health reply differs from the requested challenge or boot UUID')
	}
	if sample.state !in ['starting', 'responsive', 'stalled', 'unavailable'] {
		return error('unknown live desktop health state')
	}
	now := hwhost.now_ms()
	window.samples << TimedLiveSample{window.request_ms, now, sample}
	os.write_file(path, json2.encode(window.samples) + '\n')!
	if sample.state != 'responsive' { return error('live desktop health reported ${sample.state}') }
	window.challenge = ''
	window.next_ms = now + live_spacing_ms
}
