// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
module sched
__global fixture_continuation fn () = unsafe { nil }
pub fn fixture_hook(callback fn ()) { fixture_continuation = callback }
pub fn yield(_ bool) {
	callback := fixture_continuation
	if callback != unsafe { nil } { callback() }
}
