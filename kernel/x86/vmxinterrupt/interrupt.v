// SPDX-License-Identifier: GPL-2.0-only
module vmxinterrupt

const interrupt_flag = u64(1) << 9
const interrupt_shadow = u64(3) // Blocking by STI or MOV SS.
const valid_event = u32(1) << 31
const event_key = valid_event | 0x7ff // Valid bit, interruption type and vector.
const failed_entry = u64(1) << 31

pub struct Pending {
mut:
	queued bool
	vector u8
}

pub struct Entry {
pub:
	information u32
	window      bool
}

pub fn (mut pending Pending) queue(vector u8) bool {
	if pending.queued {
		return false
	}
	pending.queued = true
	pending.vector = vector
	return true
}

pub fn (pending &Pending) waiting() bool {
	return pending.queued
}

// Intel SDM volume 3C, 26.2 and 27.3.1.5. Active and HLT guests accept
// external interrupt injection. Shutdown and wait-for-SIPI guests do not.
pub fn (pending &Pending) prepare(rflags u64, blocking u64, activity u64) Entry {
	if !pending.queued || activity > 1 {
		return Entry{}
	}
	if rflags & interrupt_flag == 0 || blocking & interrupt_shadow != 0 {
		return Entry{ window: true }
	}
	return Entry{ information: valid_event | u32(pending.vector) }
}

// Intel SDM volume 3C, 28.2.4. Retain an entry that failed or exited while
// vectoring the queued interrupt. Only consume after successful delivery.
pub fn (mut pending Pending) complete(entry Entry, reason u64, vectoring u32) {
	if entry.information != 0 && reason & failed_entry == 0
		&& vectoring & event_key != entry.information {
		pending.queued = false
	}
}
