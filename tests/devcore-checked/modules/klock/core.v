// SPDX-License-Identifier: GPL-2.0-only
module klock

pub struct Lock {
mut:
	held bool
}
pub fn (mut lock Lock) acquire() {
	assert !lock.held
	lock.held = true
}
pub fn (mut lock Lock) release() {
	assert lock.held
	lock.held = false
}
