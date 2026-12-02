// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name:      'warmboot'
		guest:     'tests/warmboot/guest.v'
		scenarios: [hwhost.Scenario{
			name:     'entry'
			about:    'transfer to a second ARM64 kernel entry in one firmware boot'
			arches:   ['aarch64']
			cmdline:  'vinix.warmboot_selftest=1'
			qemu:     ['-smp', '1']
			required: [
				'WARMBOOT START resident ARM64 kernel',
				'WARMBOOT PASS replacement ARM64 kernel reached its own page tables',
				'HWTEST START entry',
				'HWTEST PASS entry',
			]
			ending:   .running
			timeout:  60
		}]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
