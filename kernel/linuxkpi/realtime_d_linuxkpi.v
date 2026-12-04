// SPDX-License-Identifier: GPL-2.0-or-later
// Native wall clock ownership for the Linux realtime API.
module linuxkpi

import lib
import time

#include "linuxkpi_realtime_native.h"

@[export: 'vinix_linuxkpi_realtime_snapshot']
fn realtime_snapshot(seconds &i64, nanoseconds &i64) {
	if seconds == unsafe { nil } || nanoseconds == unsafe { nil } {
		lib.kpanic(unsafe { nil }, c'linuxkpi: invalid realtime output borrow')
		return
	}
	// clock_now samples the hardware counter and clock discipline together
	// under the native clock lock. It observes clock_settime, slew, frequency
	// adjustments and realtime advancement after suspend.
	stamp := time.clock_now(time.clock_type_realtime) or {
		lib.kpanic(unsafe { nil }, c'linuxkpi: realtime clock unavailable')
		return
	}
	unsafe {
		*seconds = stamp.tv_sec
		*nanoseconds = stamp.tv_nsec
	}
}
