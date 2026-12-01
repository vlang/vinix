// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name:         'remote-screen-sharing'
		guest:        'tests/remote-screen-sharing/guest'
		guest_flags:  ['-enable-globals', '-manualfree']
		module_paths: ['.']
		scenarios:    [hwhost.Scenario{
			name:     'screen-sharing'
			about:    'same-account Unix peer credentials, local consent, clipboard and framebuffer revocation'
			arches:   ['aarch64', 'x86_64']
			required: ['HWTEST START screen-sharing', 'HWTEST PASS screen-sharing']
			ending:   .poweroff
			timeout:  35
		}]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
