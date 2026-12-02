// SPDX-License-Identifier: GPL-2.0-or-later
module vmtrial

import crypto.rand
import json2
import os
import time
import tools.sourcecommand

const prior_boot = '11111111-2222-4333-8444-555555555555'
const candidate_boot = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'

fn vm_trial_workspace() !string {
	path := os.join_path(os.temp_dir(), 'vinix-slot-state-' + rand.bytes(8)!.hex())
	os.mkdir(path, mode: 0o700)!
	return path
}

fn new_ticket(timeout time.Duration) !Ticket {
	return Ticket{
		format:           1
		challenge:        rand.bytes(32)!.hex()
		current_esp:      '20000000-0000-4000-8000-000000000001'
		candidate_esp:    '20000000-0000-4000-8000-000000000002'
		previous_boot_id: prior_boot
		deadline_ns:      now() + u64(timeout)
	}
}

fn test_confirmation_is_bound_to_the_ticket_and_committed_once() {
	state := vm_trial_workspace()!
	defer { os.rmdir_all(state) or {} }
	ticket := new_ticket(time.minute)!
	publish(state, ticket)!
	assert !accepted(state, ticket)!
	confirm(state, ticket, candidate_boot) or { assert err.msg().contains('read the active') }
	assert !accepted(state, ticket)!
	captured := read(state)!
	assert json2.encode(captured) == json2.encode(ticket)
	assert os.stat(state + '/' + ticket_name)!.mode & 0o777 == 0o600
	confirm(state, captured, prior_boot) or { assert err.msg().contains('fresh boot UUID') }
	assert !accepted(state, ticket)!
	confirm(state, captured, candidate_boot)!
	assert accepted(state, ticket)!
	path := state + '/' + confirmation_name(ticket)
	saved := os.read_file(path)!
	assert os.stat(path)!.mode & 0o777 == 0o600
	assert json2.decode[Confirmation](saved, strict: true)!.boot_id == candidate_boot
	confirm(state, captured, candidate_boot) or { assert err.msg().contains('already confirmed') }
	assert os.read_file(path)! == saved
	close(state, ticket)!
	close(state, ticket)!
	assert os.ls(state)!.len == 0
}

fn test_expired_and_replaced_tickets_cannot_be_confirmed() {
	state := vm_trial_workspace()!
	defer { os.rmdir_all(state) or {} }
	old := new_ticket(time.minute)!
	publish(state, old)!
	captured := read(state)!
	confirm(state, captured, candidate_boot)!
	os.write_file(state + '/' + pending_name, 'incomplete record')!
	os.chmod(state + '/' + pending_name, 0o600)!
	next := new_ticket(time.minute)!
	publish(state, next)!
	confirm(state, captured, candidate_boot) or { assert err.msg().contains('ticket changed') }
	assert !os.exists(state + '/' + confirmation_name(old))
	assert !os.exists(state + '/' + pending_name)
	assert !accepted(state, next)!
	close(state, next)!

	ticket := new_ticket(400 * time.millisecond)!
	publish(state, ticket)!
	before_deadline := read(state)!
	for now() < ticket.deadline_ns {
		time.sleep(20 * time.millisecond)
	}
	confirm(state, before_deadline, candidate_boot) or { assert err.msg().contains('deadline expired') }
	assert !accepted(state, ticket)!
	close(state, ticket)!
}

fn test_controller_can_observe_a_timely_confirmation_after_the_deadline() {
	state := vm_trial_workspace()!
	defer { os.rmdir_all(state) or {} }
	ticket := new_ticket(500 * time.millisecond)!
	publish(state, ticket)!
	confirm(state, read(state)!, candidate_boot)!
	for now() < ticket.deadline_ns {
		time.sleep(20 * time.millisecond)
	}
	assert accepted(state, ticket)!
	close(state, ticket)!
}

fn test_private_state_refuses_replaced_directories_and_unsafe_ticket_types() {
	root := vm_trial_workspace()!
	defer { os.rmdir_all(root) or {} }
	state := root + '/vm'
	os.mkdir(state, mode: 0o700)!
	ticket := new_ticket(time.minute)!
	publish(state, ticket)!
	captured := read(state)!
	saved := root + '/original'
	os.rename(state, saved)!
	os.mkdir(state, mode: 0o700)!
	publish(state, ticket)!
	confirm(state, captured, candidate_boot) or { assert err.msg().contains('ticket changed') }
	assert !accepted(state, ticket)!
	assert !accepted(saved, ticket)!
	close(state, ticket)!
	close(saved, ticket)!

	name := state + '/' + ticket_name
	source := root + '/other'
	os.write_file(source, 'preserve')!
	os.symlink(source, name)!
	publish(state, ticket) or { assert err.msg().contains('private regular file') }
	assert os.is_link(name) && os.read_file(source)! == 'preserve'
	os.rm(name)!
	os.chmod(state, 0o755)!
	publish(state, ticket) or { assert err.msg().contains('mode 0700') }
	assert !os.exists(name)
}

fn test_ticket_deadline_uses_the_same_epoch_across_processes() {
	root := vm_trial_workspace()!
	defer { os.rmdir_all(root) or {} }
	state := root + '/state'
	os.mkdir(state, mode: 0o700)!
	peer := root + '/clock-peer'
	source := os.join_path(os.dir(@FILE), 'testdata', 'clock_peer.v')
	build := sourcecommand.capture([@VEXE, '-cc', 'cc', '-o', peer, source],
		os.environ(), 60, 4096, unsafe { nil })!
	assert build.status == 0, build.stderr

	before := now()
	published := sourcecommand.capture([peer, 'publish', state], os.environ(), 5, 4096,
		unsafe { nil })!
	after := now()
	assert published.status == 0, published.stderr
	ticket := read(state)!
	lifetime := u64(20 * time.second)
	assert ticket.deadline_ns >= before + lifetime && ticket.deadline_ns <= after + lifetime
	confirm(state, ticket, candidate_boot)!
	observed := sourcecommand.capture([peer, 'accept', state], os.environ(), 5, 4096,
		unsafe { nil })!
	assert observed.status == 0, observed.stderr
	close(state, ticket)!
}

fn test_contended_trial_lock_reports_a_retryable_busy_error() {
	state := vm_trial_workspace()!
	defer { os.rmdir_all(state) or {} }
	ticket := new_ticket(time.minute)!
	publish(state, ticket)!
	locked := open_state(state, C.LOCK_EX)!
	defer { C.close(locked.fd) }
	if _ := accepted(state, ticket) {
		assert false, 'shared trial check acquired an already held exclusive lock'
	} else {
		assert is_busy(err)
	}
	assert !is_busy(error('invalid record'))
}
