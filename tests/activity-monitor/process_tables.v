// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

#include <fcntl.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

fn C.getpagesize() int
fn C.memfd_create(&char, u32) int
fn C.mmap(voidptr, uint, int, int, int, i64) voidptr
fn C.munmap(voidptr, uint) int
fn C.strtoull(&char, &&char, int) u64

struct Table {
	version u32
	record_size u32
	count u32
	total u32
	sample_ns u64
	total_memory u64
	free_memory u64
}

struct Process {
	pid i32
	ppid i32
	threads i32
	reserved i32
	memory_bytes u64
	cpu_time_ns u64
	name [64]u8
	accounting_id u64
	gpu_time_ns u64
}

fn snapshot(path string, version u32, stride int) (Table, Process) {
	fd := C.open(path.str, C.O_RDONLY)
	assert fd >= 0, path
	mut data := [65536]u8{}
	length := unsafe { C.read(fd, &data[0], data.len) }
	C.close(fd)
	assert length >= sizeof(Table)
	table := unsafe { *&Table(&data[0]) }
	assert table.version == version && table.record_size == u32(stride)
	assert length == int(sizeof(Table)) + int(table.count) * stride
	assert table.count > 0 && table.count <= table.total && table.sample_ns > 0
	for index in 0 .. int(table.count) {
		record := unsafe { &Process(&data[int(sizeof(Table)) + index * stride]) }
		if record.pid == os.getpid() {
			assert record.threads > 0
			if version == 2 {
				assert record.accounting_id > 0 && record.gpu_time_ns == max_u64
				return table, unsafe { *record }
			}
			return table, Process{pid: record.pid, threads: record.threads, memory_bytes: record.memory_bytes, cpu_time_ns: record.cpu_time_ns}
		}
	}
	panic('self missing from process table')
}

fn stat_rss(page_size u64) u64 {
	// Keep reading the stat file from changing the process's RSS.
	fd := C.open(c'/proc/self/stat', C.O_RDONLY)
	assert fd >= 0
	mut data := [512]u8{}
	got := unsafe { C.read(fd, &data[0], data.len) }
	C.close(fd)
	assert got > 0 && got < data.len
	line := unsafe { tos(&data[0], int(got)) }
	// Field 24 is RSS in pages. The command in field 2 can contain spaces.
	end := line.last_index(') ') or { panic('missing process command') }
	mut at := end + 2
	for _ in 3 .. 24 {
		for at < line.len && line[at] != ` ` { at++ }
		at++
	}
	assert at < line.len
	return unsafe { C.strtoull(&char(&data[at]), nil, 10) } * page_size
}

fn check_shared_rss() {
	page_size := u64(C.getpagesize())
	length := uint(4 * 1024 * 1024)
	// Fault in the snapshot buffers from this stack frame before measuring.
	snapshot('/dev/processes', 1, 96)
	snapshot('/dev/processes-v2', 2, 112)
	before := stat_rss(page_size)
	fd := C.memfd_create(c'activity-rss', 0)
	assert fd >= 0
	assert C.ftruncate(fd, i64(length)) == 0
	mapping := C.mmap(unsafe { nil }, length, C.PROT_READ | C.PROT_WRITE, C.MAP_SHARED, fd, 0)
	alias := C.mmap(unsafe { nil }, length, C.PROT_READ, C.MAP_SHARED, fd, 0)
	assert mapping != voidptr(C.MAP_FAILED)
	assert alias != voidptr(C.MAP_FAILED)
	C.close(fd)
	for offset := u64(0); offset < length; offset += page_size {
		unsafe { (&u8(mapping))[offset] = 1 }
		assert unsafe { (&u8(alias))[offset] } == 1
	}
	_, legacy := snapshot('/dev/processes', 1, 96)
	_, current := snapshot('/dev/processes-v2', 2, 112)
	rss := stat_rss(page_size)
	println('ACTIVITY-RSS bytes: stat=${rss} v1=${legacy.memory_bytes} v2=${current.memory_bytes}')
	assert rss >= before + 2 * length
	assert C.munmap(alias, length) == 0
	assert C.munmap(mapping, length) == 0
	assert legacy.memory_bytes == rss
	assert current.memory_bytes == rss
	println('ACTIVITY-RSS PASS: both process devices match /proc/self/stat with shared pages')
}

fn main() {
	$if amd64 {
		serial := C.open(c'/dev/com1', C.O_WRONLY)
		if serial >= 0 {
			C.dup2(serial, 1)
			C.dup2(serial, 2)
			C.close(serial)
		}
	}
	println('ACTIVITY-RSS START')
	old, legacy_self := snapshot('/dev/processes', 1, 96)
	first, current_self := snapshot('/dev/processes-v2', 2, 112)
	assert first.sample_ns >= old.sample_ns && current_self.threads == legacy_self.threads
	for _ in 0 .. 200 {
		new, process := snapshot('/dev/processes-v2', 2, 112)
		assert new.sample_ns >= first.sample_ns
		assert process.cpu_time_ns >= current_self.cpu_time_ns
		assert process.accounting_id == current_self.accounting_id
	}
	check_shared_rss()
	println('ACTIVITY-GPU-PROCDEV PASS: v1 and v2 layouts, stable identity, CPU/threads, unavailable GPU')
	for { C.sleep(1) }
}
