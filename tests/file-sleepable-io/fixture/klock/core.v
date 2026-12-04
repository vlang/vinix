// SPDX-License-Identifier: GPL-2.0-or-later
module klock

import irqstate
import sync

pub struct Lock {
mut:
	guard sync.Mutex
	saved bool
	owner u64
}

pub fn (mut spin Lock) init() { spin.guard.init() }

pub fn (mut spin Lock) destroy() {
	assert spin.owner == 0
	spin.guard.destroy()
}

pub fn (spin &Lock) held() bool { return spin.owner == sync.thread_id() }

pub fn (mut spin Lock) acquire() {
	was_enabled := irqstate.enabled()
	spin.guard.lock()
	assert spin.owner == 0
	spin.owner = sync.thread_id()
	spin.saved = was_enabled
	irqstate.set_enabled(false)
}

pub fn (mut spin Lock) release() {
	assert spin.owner == sync.thread_id()
	was_enabled := spin.saved
	spin.owner = 0
	spin.guard.unlock()
	irqstate.set_enabled(was_enabled)
}
