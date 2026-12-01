// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name:         'diagnostics'
		guest:        'tests/diagnostics/guest'
		module_paths: ['.']
		programs:     [hwhost.Program{
			source: 'desktop/services/diagnostics'
			path:   'usr/bin/vinix-diagnostics'
			flags:  ['-manualfree']
		}]
		directories:  ['var/log', 'usr/libexec', 'home/ordinary:0700']
		scenarios:    [hwhost.Scenario{
			name:     'diagnostics'
			about:    'system boot records, private session diagnostics, and redacted export'
			arches:   ['aarch64', 'x86_64']
			required: ['HWTEST START diagnostics', 'HWTEST PASS diagnostics']
			ending:   .poweroff
			timeout:  35
		}]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
