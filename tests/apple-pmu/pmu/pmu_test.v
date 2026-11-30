// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
module pmu

fn started(mut m Model) (bool, Found) {
	mut found := Found{}
	done := m.pmu.started(mut found)
	return done, found
}

fn what(m &Model) string {
	return if m.pmu.what == unsafe { nil } { '' } else { unsafe { cstring_to_vstring(m.pmu.what) } }
}

fn test_a_start() {
	mut m := new_model()
	done, found := started(mut m)
	assert done && m.violations == []
	assert m.trace == ['read f801', 'write f801 30', 'read f802']
	assert found.stage == 0x2f && found.boot_errors == 0 && found.panics == 0
	assert m.cells[0xf801] == 0x30 && m.cells[0xf80f] == 0xa4
	// Three answers and no more waiting than for them.
	assert m.now <= 150
}

fn test_a_start_shows_and_clears_the_counts() {
	for counts in 1 .. 256 {
		mut m := new_model()
		m.cells[0xf802] = u8(counts)
		done, found := started(mut m)
		assert done && m.violations == []
		assert m.trace == ['read f801', 'write f801 30', 'read f802', 'write f802 0']
		assert found.boot_errors == counts & 0xf && found.panics == counts >> 4
		assert m.cells[0xf802] == 0
	}
}

// The flag is one bit of a byte with others.
fn test_the_end() {
	for flags in 0 .. 256 {
		for off in [false, true] {
			mut m := new_model()
			m.cells[0xf80f] = u8(flags)
			assert m.pmu.ending(off) && m.violations == []
			wanted := if off { u8(flags) | 8 } else { u8(flags) & 0xf7 }
			assert m.cells[0xf80f] == wanted
			assert m.cells[0xf801] == 0
			assert m.trace == ['write f801 0', 'read f80f', 'write f80f ${wanted:x}']
		}
	}
}

fn test_it_waits_as_long_as_linux() {
	for latency in [u64(0), 10, 1000, 49000] {
		mut m := new_model()
		m.latency = latency
		done, _ := started(mut m)
		assert done && m.violations == []
	}
	mut m := new_model()
	m.latency = 51000
	done, _ := started(mut m)
	assert !done && what(m) == 'no answer'
}

const faults = [Fault.silent, .late, .other_command, .other_chip, .no_data, .extra, .parity,
	.refused]!

// Whatever goes wrong in whichever exchange is told, and the next start is whole: no
// answer of the failed exchange is taken for one to it.
fn test_every_fault_everywhere_is_told_and_got_over() {
	for fault in faults {
		for at in 0 .. 4 {
			mut m := new_model()
			m.cells[0xf802] = 0x21
			m.fault = fault
			m.fault_at = at
			done, _ := started(mut m)
			reading := at == 0 || at == 2
			if fault in [.no_data, .parity] && !reading {
				assert done
				continue
			}
			if fault == .refused && reading {
				assert done
				continue
			}
			assert !done, '${fault} ${at}'
			expected := match fault {
				.silent, .late { 'no answer' }
				.other_command, .other_chip { 'the answer is to something else' }
				.no_data { 'the answer has no data' }
				.extra { 'the answer goes on' }
				.parity { 'the data is damaged' }
				.refused { 'not acknowledged' }
				else { '' }
			}
			assert what(m) == expected
			assert m.violations == [], '${fault} ${at}'
			m.cells[0xf801] = 0x2f
			m.cells[0xf802] = 0x21
			m.trace = []
			again, found := started(mut m)
			assert again && m.violations == [], '${fault} ${at}: ${m.violations}'
			assert found.stage == 0x2f && found.boot_errors == 1 && found.panics == 2
			assert m.trace.len == 4
		}
	}
}

// The flag is written though the stage was not, and the failure told.
fn test_the_end_tries_both() {
	for fault in [Fault.silent, .late, .refused, .extra, .other_chip] {
		mut m := new_model()
		m.fault = fault
		m.fault_at = 0
		assert !m.pmu.ending(true)
		assert m.cells[0xf80f] == 0xac && m.violations == []
	}
}

// A damaged byte is not written back.
fn test_the_flag_is_not_made_from_what_was_not_read() {
	for fault in [Fault.silent, .late, .parity, .no_data, .other_command, .extra] {
		mut m := new_model()
		m.fault = fault
		m.fault_at = 1
		assert !m.pmu.ending(true)
		assert m.cells[0xf80f] == 0xa4 && m.violations == []
		assert m.trace == ['write f801 0', 'read f80f']
	}
}

// Replies that never end are given up, and nothing more is sent.
fn test_replies_without_end() {
	mut m := new_model()
	m.fault = .endless
	m.fault_at = 0
	done, _ := started(mut m)
	assert !done
	sent := m.trace.len
	assert !m.pmu.ending(false)
	assert what(m) == 'the replies do not end'
	assert m.trace.len == sent && m.violations == []
}

// A bus that is dead costs a bounded time and answers nothing.
fn test_a_dead_bus() {
	mut m := new_model()
	m.fault = .silent
	m.fault_at = 0
	m.lasting = true
	done, _ := started(mut m)
	assert !done && m.now <= 60000
	before := m.now
	assert !m.pmu.ending(true)
	assert m.now - before <= 250000 && m.violations == []
}
