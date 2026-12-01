// SPDX-License-Identifier: GPL-2.0-only
module smc

import apple.smc.core as smccore
import time

// The t8103 Sera PMU stores a six-byte offset for the SMC's CLKM counter.
// See Linux's rtc-macsmc.c and t8103.dtsi.
const sera_rtc_offset = u32(0xd100)
const rtc_bytes = 6
const key_clkm = u32(0x434c4b4d)
const rtc_ticks_per_second = u64(32768)
const earliest_m1_epoch = i64(1577836800) // 2020-01-01 UTC

// A loader without EFI GetTime can leave Vinix at the Unix epoch. Read the
// hardware clock before starting the SMC worker or any userspace process.
fn seed_realtime(state voidptr, mut pmu Pmu) {
	if !pmu.present() {
		return
	}
	wall := time.clock_now(time.clock_type_realtime) or { return }
	if wall.tv_sec >= earliest_m1_epoch {
		return
	}

	mut offset := u64(0)
	for i in 0 .. rtc_bytes {
		byte := pmu.read_byte(sera_rtc_offset + u32(i)) or {
			println('apple-smc: could not read RTC offset')
			return
		}
		offset |= u64(byte) << (8 * i)
	}
	mut counter := [rtc_bytes]u8{}
	result := smccore.vinix_smc_read_key(state, key_clkm, rtc_bytes, &counter[0])
	if result != 0 {
		C.kprintf(c'apple-smc: could not read RTC counter: %s\n', smccore.vinix_smc_error(result))
		return
	}

	// The sum wraps at 48 bits. The top bit marks a negative Unix time.
	ticks := (smccore.little_endian(&counter[0], rtc_bytes) + offset) & ((u64(1) << 48) - 1)
	seconds := i64(ticks / rtc_ticks_per_second)
	if ticks & (u64(1) << 47) != 0 || seconds < earliest_m1_epoch {
		println('apple-smc: hardware clock has no usable date')
		return
	}
	nanoseconds := i64(ticks % rtc_ticks_per_second * 1_000_000_000 / rtc_ticks_per_second)
	if time.set_realtime(time.TimeSpec{seconds, nanoseconds}, true) {
		C.kprintf(c'apple-smc: hardware clock set realtime to %lld\n', seconds)
	}
}
