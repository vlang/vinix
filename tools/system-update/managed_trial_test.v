// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.rand
import os
import time
import tools.development.vmtrial

fn test_managed_trial_confirmation_checks_remaining_spacing_before_inputs() {
	state := os.join_path(os.temp_dir(), 'vinix-trial-update-' + rand.bytes(8)!.hex())
	os.mkdir(state, mode: 0o700)!
	defer { os.rmdir_all(state) or {} }
	ticket := vmtrial.Ticket{
		format:           1
		challenge:        rand.bytes(32)!.hex()
		current_esp:      '20000000-0000-4000-8000-000000000001'
		candidate_esp:    '20000000-0000-4000-8000-000000000002'
		previous_boot_id: '11111111-2222-4333-8444-555555555555'
		deadline_ns:      time.sys_mono_now() + u64(5 * time.second)
	}
	vmtrial.publish(state, ticket)!
	request := Request{architecture: 'x86_64'}
	if _ := confirm_managed_trial(request, '0'.repeat(64), state, 'missing-ready',
		'missing-inventory', 'desktop') {
		assert false, 'confirmation accepted without time for health samples'
	} else {
		assert err.msg().contains('insufficient time for desktop health observation')
	}
	assert !vmtrial.accepted(state, ticket)!
	vmtrial.close(state, ticket)!
}
