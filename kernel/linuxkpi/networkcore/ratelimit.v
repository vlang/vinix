// SPDX-License-Identifier: GPL-2.0-only
// Allocation-free Linux-style fixed-window admission. The caller serializes
// state and supplies one monotonic counter in its chosen unit.
module networkcore

pub struct RateDecision {
pub:
	allowed bool
	suppressed u32
}

pub struct RateLimiter {
mut:
	started bool
	begin u64
	printed u32
	missed u32
}

// interval must fit the positive signed half of the counter's range.
// The strict expiry comparison matches Linux time_is_before_jiffies().
pub fn (mut limiter RateLimiter) admit(now u64, interval u64, burst u32) RateDecision {
	if interval == 0 { return RateDecision{allowed: true} }
	if interval > 0x7fffffffffffffff { return RateDecision{} }
	mut suppressed := u32(0)
	if !limiter.started {
		limiter.started = true
		limiter.begin = now
	} else if i64(now - limiter.begin) > i64(interval) {
		suppressed = limiter.missed
		limiter.missed = 0
		limiter.printed = 0
		limiter.begin = now
	}
	if limiter.printed < burst {
		limiter.printed++
		return RateDecision{allowed: true, suppressed: suppressed}
	}
	// A long flood cannot wrap the diagnostic counter back to zero.
	if limiter.missed != 0xffffffff { limiter.missed++ }
	return RateDecision{suppressed: suppressed}
}
