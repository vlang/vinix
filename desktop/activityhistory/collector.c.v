// SPDX-License-Identifier: GPL-2.0-or-later
module activityhistory

#include <fcntl.h>
#include <unistd.h>

pub struct Collector {
mut:
	next_ms       u64
	previous_ms   u64
	previous_wall u64
	previous_cpu  CpuCounter
	previous_io   [4]u64
	io_valid      bool
	buffer        [4096]u8
}

pub fn (c &Collector) due(monotonic_ms u64) bool {
	return monotonic_ms > 0 && monotonic_ms >= c.next_ms
}

fn (mut c Collector) read(proc_root string, name string) ?string {
	path := proc_root + name
	defer { unsafe { path.free() } }
	fd := C.open(&char(path.str), C.O_RDONLY | C.O_CLOEXEC | C.O_NONBLOCK, 0)
	if fd < 0 { return none }
	defer { C.close(fd) }
	count := C.read(fd, unsafe { &c.buffer[0] }, u32(c.buffer.len))
	if count <= 0 || (count == c.buffer.len && name != '/stat') { return none }
	// cpu_snapshot reads the complete aggregate line at the beginning even
	// when the remainder of /proc/stat exceeds the collector's read buffer.
	return unsafe { tos(&c.buffer[0], int(count)) }
}

fn (mut c Collector) measure(proc_root string, wall_ms u64, elapsed_ms u64) Sample {
	mut point := Sample{ wall_ms: wall_ms }
	mut cpu := CpuCounter{}
	if raw := c.read(proc_root, '/stat') { cpu = cpu_snapshot(raw).all }
	if elapsed_ms > 0 {
		if percent := cpu_percent(cpu, c.previous_cpu) { point.set(0, percent) }
	}
	c.previous_cpu = cpu
	if raw := c.read(proc_root, '/meminfo') {
		memory := memory_snapshot(raw, 0, 0)
		if memory.total > 0 { point.set(1, f64(memory.used()) * 100.0 / f64(memory.total)) }
	}
	mut counters := [4]u64{}
	mut valid := false
	if raw := c.read(proc_root, '/activity_io') {
		if totals := io_counters(raw) {
			counters = totals
			valid = true
		}
	}
	if valid && c.io_valid && elapsed_ms > 0 {
		for i, value in counters {
			if speed := rate(value, c.previous_io[i], elapsed_ms) { point.set(i + 2, speed) }
		}
	}
	c.previous_io = counters
	c.io_valid = valid
	return point
}

pub fn (mut c Collector) tick(home string, monotonic_ms u64, wall_ms u64) {
	c.tick_at(home, '/proc', monotonic_ms, wall_ms)
}

fn (mut c Collector) tick_at(home string, proc_root string, monotonic_ms u64, wall_ms u64) {
	if !c.due(monotonic_ms) { return }
	c.next_ms = monotonic_ms + checkpoint_ms
	previous_ms := c.previous_ms
	c.previous_ms = 0
	if wall_ms == 0 { return }
	home_fd := open_home(home)
	if home_fd < 0 { return }
	defer { C.close(home_fd) }
	mut archive := Archive{}
	if archive.acquire(home_fd, false) != .locked { return }
	defer { archive.close() }
	snapshot, state := archive.read()
	if state != .loaded { return }
	mut record := &Record{}
	defer { unsafe { free(record) } }
	unsafe { *record = snapshot }
	latest := if record.count > 0 { record.points[record.count - 1].wall_ms } else { u64(0) }
	if latest > 0 && wall_ms >= latest && wall_ms - latest < 1000 { return }
	// UI and collector own the same lease exclusively. A different latest
	// point means the UI updated the archive between collector checkpoints.
	continuous := previous_ms > 0 && monotonic_ms > previous_ms
		&& monotonic_ms - previous_ms <= 2 * checkpoint_ms && latest == c.previous_wall && wall_ms > latest
	elapsed := if continuous { monotonic_ms - previous_ms } else { u64(0) }
	point := c.measure(proc_root, wall_ms, elapsed)
	if point.valid == 0 { return }
	record.prune(wall_ms)
	if record.count > 0 && !continuous && record.points[record.count - 1].wall_ms < wall_ms - 1 {
		record.append(Sample{ wall_ms: wall_ms - 1 })
	}
	record.append(point)
	data := record.encode()
	defer { unsafe { data.free() } }
	if archive.publish(data, true) {
		c.previous_ms = monotonic_ms
		c.previous_wall = wall_ms
	}
}
