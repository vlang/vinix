// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The address filter (DAPF) of the MTP's DART: the registers outside of memory that the
// MTP may reach, its pins and serial buses. iBoot describes it in the DART's node and
// leaves the rest to whoever starts the MTP: XNU, or m1n1 for Linux. From m1n1 src/dapf.c
// (MIT and GPL-2.0-only), dapf_init() and dapf_init_t8110a(); what reads back, and the
// lock, are from Linux's apple-dart.c (GPL-2.0-only), apple_dart_dapf_replay().
module mtpcore

pub const filter_record = u32(52)
pub const filter_slots = u32(16)
const filter_stride = u64(0x40)

const filter_control = u64(0x00)
const filter_access = u64(0x04)
const filter_start = u64(0x08)
const filter_end = u64(0x10)
const filter_kind = u64(0x20)

// Of the DART: what is locked until the next reset.
const filter_locked = u32(1) << 2

const instance_record = u32(16)
const instance_dapf = u32(0x44415046) // DAPF

// Which of the registers of a DART is its address filter: the DART's `instance` property
// names them in their order, with 16 bytes each. -1 if none is, or the list is none.
pub fn filter_instance(data &u8, length u32) int {
	if data == unsafe { nil } || length == 0 || length % instance_record != 0 {
		return -1
	}
	for at := u32(0); at < length; at += instance_record {
		if le32(unsafe { data + at }) == instance_dapf {
			return int(at / instance_record)
		}
	}
	return -1
}

fn (c &Core) filter_holds(index u32) bool {
	record := unsafe { c.board.filter_list + index * filter_record }
	slot := c.board.filter + filter_stride * u64(index)
	// The low two bits of an end are not kept.
	return c.read64(slot + filter_start) == le64(record)
		&& c.read64(slot + filter_end) | 3 == le64(unsafe { record + 8 }) | 3
}

fn (mut c Core) set_filter() bool {
	c.stage = .filter
	b := unsafe { &c.board }
	count := b.filter_length / filter_record
	if b.filter_list == unsafe { nil } || count == 0 || b.filter_length % filter_record != 0
		|| count > filter_slots || b.filter_span < filter_stride * u64(count) {
		return c.fail('the list of the filter', 0, u64(b.filter_length))
	}
	for i in u32(0) .. count {
		record := unsafe { b.filter_list + i * filter_record }
		if le64(record) > le64(unsafe { record + 8 }) {
			return c.fail('the list of the filter', 0, le64(record))
		}
	}
	locked := c.read32(b.dart + dart_protect_lock) & filter_locked != 0
	if !locked {
		for i in u32(0) .. count {
			record := unsafe { b.filter_list + i * filter_record }
			slot := b.filter + filter_stride * u64(i)
			access := unsafe { le32(record + 24) }
			high := unsafe { u32(record[49]) }
			low := unsafe { u32(record[50]) }
			c.write32(slot + filter_access, access)
			c.write64(slot + filter_start, le64(record))
			c.write64(slot + filter_end, le64(unsafe { record + 8 }))
			c.write32(slot + filter_control, high << 4 | low)
			c.write32(slot + filter_kind, le32(unsafe { record + 16 }))
		}
	}
	// m1n1 does not look, so a range that reads back otherwise is told and no more.
	mut differ := u32(0)
	for i in u32(0) .. count {
		if !c.filter_holds(i) {
			differ++
		}
	}
	c.note(.filter, u64(count), u64(differ), u64(locked))
	return true
}
