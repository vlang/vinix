// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name:      'livepatch'
		guest:     'tests/livepatch/guest.v'
		scenarios: [hwhost.Scenario{
			name:      'echo'
			about:     'apply and roll back a patch while IPv4 and IPv6 sockets stay open'
			arches:    ['aarch64', 'x86_64']
			required:  ['HWTEST START echo',
				'LIVEPATCH PASS apply, replace and rollback on open IPv4 and IPv6 sockets in one boot',
				'HWTEST PASS echo']
			forbidden: ['LIVEPATCH FAIL']
			ending:    .poweroff
			timeout:   45
		}]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
