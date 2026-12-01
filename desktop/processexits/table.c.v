// SPDX-License-Identifier: GPL-2.0-or-later
module processexits

#include <fcntl.h>
#include <unistd.h>

const capacity = 256
const header_bytes = 16

// Version 1 of the kernel's /dev/process-exits ABI.
pub struct Record {
pub:
	pid            i32
	status         i32
	accounting_id  u64
	at_ns          u64
	cpu_ns         u64
	gpu_ns         u64
	peak_rss_bytes u64
	received_bytes u64
	sent_bytes     u64
	wakeups        u64
}

pub struct Table {
mut:
	version     u32
	record_size u32
	count       u32
	reserved    u32
	records     [capacity]Record
}

pub fn (mut table Table) read() bool {
	table.count = 0
	fd := C.open(c'/dev/process-exits', C.O_RDONLY | C.O_NONBLOCK | C.O_CLOEXEC | C.O_NOFOLLOW, 0)
	if fd < 0 { return false }
	defer { C.close(fd) }
	for {
		got := C.read(fd, table, u32(sizeof(Table)))
		if got < 0 && C.errno == C.EINTR { continue }
		if got < header_bytes || table.version != 1 || table.record_size != u32(sizeof(Record))
			|| table.count > capacity || table.reserved != 0
			|| got != header_bytes + i64(table.count) * i64(sizeof(Record)) {
			table.count = 0
			return false
		}
		return true
	}
	return false
}

pub fn (table &Table) len() int {
	return int(table.count)
}

pub fn (table &Table) at(index int) Record {
	return table.records[index]
}

pub fn (table &Table) find(accounting_id u64) ?Record {
	for index in 0 .. table.len() {
		if table.records[index].accounting_id == accounting_id { return table.records[index] }
	}
	return none
}
