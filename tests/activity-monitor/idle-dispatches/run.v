// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name: 'activity-idle-dispatches'
		guest: 'tests/activity-monitor/idle-dispatches/guest'
		scenarios: [
			hwhost.Scenario{
				name: 'idle-dispatches'
				about: 'per-process dispatch after an empty run-queue scan'
				arches: ['aarch64', 'x86_64']
				qemu: ['-smp', '1']
				required: ['HWTEST START idle-dispatches', 'HWTEST PASS idle-dispatches']
				ending: .poweroff
				timeout: 110
			},
		]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
