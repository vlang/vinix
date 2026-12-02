// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time
import tools.development.vmtrial

fn run() ! {
	if os.args.len != 3 { return error('expected operation and VM trial state') }
	state := os.args[2]
	match os.args[1] {
		'publish' {
			vmtrial.publish(state, vmtrial.Ticket{
				format:           1
				challenge:        'a'.repeat(64)
				current_esp:      '20000000-0000-4000-8000-000000000001'
				candidate_esp:    '20000000-0000-4000-8000-000000000002'
				previous_boot_id: '11111111-2222-4333-8444-555555555555'
				deadline_ns:      vmtrial.now() + u64(20 * time.second)
			})!
		}
		'accept' {
			if !vmtrial.accepted(state, vmtrial.read(state)!)! {
				return error('could not observe the other process’s confirmation')
			}
		}
		else { return error('unknown peer operation') }
	}
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
