// SPDX-License-Identifier: GPL-2.0-only
module networkcore

fn test_rate_limit_exact_burst_expiry_and_report_once() {
	mut limiter := RateLimiter{}
	for _ in 0 .. 10 {
		decision := limiter.admit(0, 5000, 10)
		assert decision.allowed
		assert decision.suppressed == 0
	}
	assert !limiter.admit(0, 5000, 10).allowed
	assert !limiter.admit(5000, 5000, 10).allowed
	decision := limiter.admit(5001, 5000, 10)
	assert decision.allowed
	assert decision.suppressed == 2
	for _ in 0 .. 9 {
		next := limiter.admit(5001, 5000, 10)
		assert next.allowed
		assert next.suppressed == 0
	}
	assert !limiter.admit(5001, 5000, 10).allowed
	next_window := limiter.admit(10002, 5000, 10)
	assert next_window.allowed
	assert next_window.suppressed == 1
}

fn test_rate_limit_counter_wrap_and_backwards_sample() {
	mut wrap := RateLimiter{}
	for _ in 0 .. 10 { assert wrap.admit(~u64(0) - 2500, 5000, 10).allowed }
	assert !wrap.admit(2499, 5000, 10).allowed
	rolled := wrap.admit(2500, 5000, 10)
	assert rolled.allowed
	assert rolled.suppressed == 1
	mut backwards := RateLimiter{}
	for _ in 0 .. 10 { assert backwards.admit(10000, 5000, 10).allowed }
	assert !backwards.admit(9000, 5000, 10).allowed
	assert !backwards.admit(15000, 5000, 10).allowed
	resumed := backwards.admit(15001, 5000, 10)
	assert resumed.allowed
	assert resumed.suppressed == 2
}

fn test_rate_limit_zero_interval_and_zero_burst() {
	mut disabled := RateLimiter{}
	for _ in 0 .. 100 {
		decision := disabled.admit(17, 0, 0)
		assert decision.allowed
		assert decision.suppressed == 0
	}
	assert !disabled.started
	mut deny := RateLimiter{}
	assert !deny.admit(10, 5000, 0).allowed
	expired := deny.admit(5011, 5000, 0)
	assert !expired.allowed
	assert expired.suppressed == 1
	assert deny.missed == 1
}

fn test_rate_limit_suppressed_count_saturates() {
	mut limiter := RateLimiter{
		started: true
		begin: 1
		printed: 10
		missed: 0xfffffffe
	}
	assert !limiter.admit(1, 5000, 10).allowed
	assert !limiter.admit(1, 5000, 10).allowed
	assert limiter.missed == 0xffffffff
	report := limiter.admit(5002, 5000, 10)
	assert report.allowed
	assert report.suppressed == 0xffffffff
	assert limiter.missed == 0
}
