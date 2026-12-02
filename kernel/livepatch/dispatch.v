// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module livepatch

import katomic
import klock
import livepatch.format

pub struct State {
pub:
	generation   u64
	active       bool
	can_rollback bool
}

pub enum UpdateResult {
	ok
	stale
	no_rollback
	exhausted
}

__global (
	echo_lock         klock.Lock
	echo_enabled      u32
	echo_generation   u64
	echo_program      format.Program
	echo_previous     format.Program
	echo_can_rollback bool
)

pub fn echo_state() State {
	echo_lock.acquire()
	defer { echo_lock.release() }
	return State{
		generation:   echo_generation
		active:       echo_program.active()
		can_rollback: echo_can_rollback
	}
}

// Called only after authorization and format verification. Compare the
// generation and publish the entire replacement under the same lock.
pub fn update_echo(command &format.Command) UpdateResult {
	echo_lock.acquire()
	defer { echo_lock.release() }
	if command.generation != echo_generation { return .stale }
	if echo_generation == ~u64(0) { return .exhausted }
	if command.rollback {
		if !echo_can_rollback { return .no_rollback }
		echo_program = echo_previous
		echo_previous = format.Program{}
		echo_can_rollback = false
	} else {
		echo_previous = echo_program
		echo_program = command.program
		echo_can_rollback = true
	}
	echo_generation++
	katomic.store(mut &echo_enabled, u32(echo_program.active()))
	return .ok
}

// An in-flight call observes one complete program. Programs cannot retain
// kernel state across calls. The inactive path needs only one atomic load.
pub fn allow_echo(length u32, ipv6 bool) bool {
	if katomic.load(&echo_enabled) == 0 { return true }
	echo_lock.acquire()
	defer { echo_lock.release() }
	return echo_program.allow(length, ipv6)
}
