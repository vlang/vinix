// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn main() {
	staged := os.getenv_opt('VINIX_SESSION_GUEST_BIN_DIR') or { 'build/services' }
	binaries := ['vinix-session', 'vinix-timesync', 'vinix-service-runner'].map(hwhost.RootBinary{
		source: os.join_path(staged, it)
		path:   'usr/bin/' + it
	})
	suite := hwhost.Suite{
		name:         'session-services'
		guest:        'tests/session-services/guest.v'
		guest_flags:  ['-enable-globals']
		module_paths: ['.', 'tools/accounts']
		programs:     [hwhost.Program{source: 'tools/accounts/admin.v', path: 'usr/bin/vinix-admin'}]
		binaries:     binaries
		scenarios:    [hwhost.Scenario{
			name:     'session-services'
			about:    'standalone session services, retry budget and private diagnostics'
			arches:   ['aarch64', 'x86_64']
			required: ['HWTEST START session-services', 'SERVICE CHECK: three failed spawns',
				'SERVICE CHECK: desktop health starting, responsive, stalled, recovered and unavailable PASS',
				'SERVICE CHECK: boot-bound desktop health receipts PASS',
				'SERVICE CHECK: ordinary private service log tail and refusal PASS',
				'HWTEST PASS session-services']
			ending:   .running
			timeout:  90
		}]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
