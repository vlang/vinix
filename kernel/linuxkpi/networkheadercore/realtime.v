// SPDX-License-Identifier: GPL-2.0-or-later
// Linux realtime interfaces over the native disciplined wall clock.
@[translated]
module networkheadercore

#include "linuxkpi_network_time_v_contract.h"

@[typedef]
struct C.vnt_ktime {}
@[typedef]
struct C.vnt_offset {}
struct C.timespec64 {
mut:
	tv_sec i64
	tv_nsec i64
}

@[c_extern]
__global C.TK_OFFS_REAL i32

fn C.BUG_ON(bool)
fn C.vinix_linuxkpi_realtime_snapshot(&i64, &i64)
fn C.timespec64_to_ktime(C.timespec64) C.vnt_ktime

// Preserve the original Linux record. A single native owner operation fills
// both fields, so a clock change cannot split seconds and nanoseconds.
@[export: 'ktime_get_real_ts64']
pub fn realtime_ts64(value &C.timespec64) {
	C.BUG_ON(value == unsafe { nil })
	seconds := unsafe { &i64(C.vinix_stack_alloc(sizeof(i64))) }
	nanoseconds := unsafe { &i64(C.vinix_stack_alloc(sizeof(i64))) }
	C.vinix_linuxkpi_realtime_snapshot(seconds, nanoseconds)
	unsafe {
		C.memcpy(&value.tv_sec, seconds, sizeof(i64))
		C.memcpy(&value.tv_nsec, nanoseconds, sizeof(i64))
	}
}

@[export: 'ktime_get_with_offset']
pub fn realtime_with_offset(offset C.vnt_offset) C.vnt_ktime {
	mut selector := i32(0)
	unsafe { C.memcpy(&selector, &offset, sizeof(i32)) }
	// The unchanged e1000e profile requests REAL. Native BOOT and TAI
	// offset services are not exposed; do not return a different clock.
	C.BUG_ON(selector != C.TK_OFFS_REAL)
	value := unsafe { &C.timespec64(C.vinix_stack_alloc(sizeof(C.timespec64))) }
	realtime_ts64(value)
	// Keep Linux's original conversion and representable-range behavior.
	return C.timespec64_to_ktime(unsafe { *value })
}
