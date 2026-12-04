// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
module hpet
__global fixture_time u64
pub fn fixture_reset() { fixture_time = 0 }
pub fn nanoseconds() u64 { fixture_time += 1000; return fixture_time }
