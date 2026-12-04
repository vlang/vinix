// SPDX-License-Identifier: GPL-2.0-only
// The lifecycle fixture is single-threaded; native atomic publication is
// checked by the kernel build and IRQ integration tests, not this model.
module katomic

pub fn load[T](value &T) T { return unsafe { *value } }
pub fn store[T](mut value T, desired T) { value = desired }
