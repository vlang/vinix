// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name:      'cgroup-process-counts'
		guest:     'tests/resource-groups/process-counts/guest'
		scenarios: [
			hwhost.Scenario{
				name:     'process-counts'
				about:    'direct and subtree process counts through migration, exit and namespace boundaries'
				arches:   ['aarch64', 'x86_64']
				qemu:     ['-smp', '1']
				required: ['HWTEST START process-counts', 'HWTEST PASS process-counts']
				ending:   .poweroff
				timeout:  120
			},
		]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
