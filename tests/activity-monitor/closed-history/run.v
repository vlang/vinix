// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name:         'closed-activity-history'
		guest:        'tests/activity-monitor/closed-history/guest'
		module_paths: ['.']
		guest_flags:  ['-enable-globals']
		programs:     [hwhost.Program{
			source: 'desktop/services/session'
			path:   'usr/bin/vinix-session'
			flags:  ['-enable-globals', '-manualfree']
		}]
		directories:  ['home/ordinary:0700']
		scenarios:    [hwhost.Scenario{
			name:     'closed-history'
			about:    'the ordinary session broker continues opted-in aggregate Activity history without an app'
			arches:   ['aarch64', 'x86_64']
			required: ['HWTEST START closed-history', 'HWTEST ORDINARY ACTIVITY',
				'HWTEST PASS closed-history']
			ending:   .poweroff
			timeout:  110
		}]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
