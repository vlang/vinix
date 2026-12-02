// SPDX-License-Identifier: GPL-2.0-or-later
module fixture

#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <sys/vfs.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

@[typedef]
struct C.pthread_t {}

@[typedef]
struct C.pthread_barrier_t {}
struct C.timespec { tv_sec i64 tv_nsec i64 }
struct C.rusage { ru_nvcsw i64 ru_nivcsw i64 ru_minflt i64 ru_majflt i64 }
struct C.statfs { f_type i64 }

fn C.syscall(i64, ...) i64
fn C.fcntl(i32, i32, ...) i32
fn C.ioctl(i32, u64, ...) i32
fn C.read(i32, voidptr, u64) i64
fn C.pread(i32, voidptr, u64, i64) i64
fn C.write(i32, voidptr, u64) i64
fn C.open(&char, i32, ...) i32
fn C.close(i32) i32
fn C.dup(i32) i32
fn C.dup2(i32, i32) i32
fn C.fork() i32
fn C.getppid() i32
fn C.getuid() u32
fn C.getgid() u32
fn C.waitpid(i32, &i32, i32) i32
fn C.WIFEXITED(i32) bool
fn C.WEXITSTATUS(i32) i32
fn C.execv(&char, voidptr) i32
fn C.pthread_create(&C.pthread_t, voidptr, fn (voidptr) voidptr, voidptr) i32
fn C.pthread_join(C.pthread_t, voidptr) i32
fn C.pthread_barrier_init(&C.pthread_barrier_t, voidptr, u32) i32
fn C.pthread_barrier_wait(&C.pthread_barrier_t) i32
fn C.pthread_barrier_destroy(&C.pthread_barrier_t) i32
fn C.clock_gettime(i32, &C.timespec) i32
fn C.getrusage(i32, &C.rusage) i32
fn C.sysconf(i32) i64
fn C.statfs(&char, &C.statfs) i32
fn C.mmap(voidptr, uint, i32, i32, i32, i64) voidptr
fn C.munmap(voidptr, uint) i32
fn C.posix_fadvise(i32, i64, i64, i32) i32
fn C.fsync(i32) i32
fn C.unlink(&char) i32
fn C.sync()
fn C.memset(voidptr, i32, uint) voidptr
fn C.usleep(u32) i32
fn C.setgroups(u32, voidptr) i32
fn C.setgid(u32) i32
fn C.setuid(u32) i32
fn C.mount(&char, &char, &char, u64, voidptr) i32
fn C.strcmp(&char, &char) i32
fn C.sscanf(&char, &char, ...) i32
fn C.puts(&char) i32
fn C.printf(&char, ...) i32
fn C.fflush(voidptr) i32
fn C.__errno_location() &i32
fn C._exit(i32)
fn C.pause() i32

const ioc_enable = u64(0x2400)
const ioc_disable = u64(0x2401)
const ioc_reset = u64(0x2403)
const ioc_id = u64(0x80082407)
const format_enabled = u64(1 << 0)
const format_running = u64(1 << 1)
const format_id = u64(1 << 2)
const format_group = u64(1 << 3)
const format_lost = u64(1 << 4)
const count_context_switches = u64(3)
const count_minor_faults = u64(5)
const count_major_faults = u64(6)
// Leave room for filesystem metadata in Vinix's backing-device cache.
const fault_file_bytes = uint(128 * 1024)
const fault_file = c'/root/perf-fault-data'
const cloexec = u64(1 << 3)
const continuation_fd = i32(40)
const discarded_fd = i32(41)
const switch_continuation_fd = i32(42)
const replaced_fd = i32(55)
const replacements = 400
const slab_classes = 18

struct Attr {
mut:
	type_ u32 = 1
	size  u32 = 128
	config u64 = 1
	period u64
	sample_type u64
	read_format u64
	flags u64 = 1 // disabled
	reserved [10]u64
}

struct SlabCounts {
mut:
	count int
	sizes [slab_classes]u64
	live  [slab_classes]u64
}

struct ContextSample {
	count   u64
	enabled u64
	running u64
}

struct FaultCounts {
	minor u64
	major u64
}

struct ReplaceContext {
	fallback i32
mut:
	ready C.pthread_barrier_t
}

fn errno() i32 { return unsafe { *C.__errno_location() } }

fn fail(stage i32) {
	unsafe {
		C.printf(c'FAIL: perf task clock stage=%d errno=%d\n', stage, errno())
		C.puts(c'FAIL END')
		C.fflush(nil)
		C._exit(1)
	}
}

fn open_event(attr &Attr, pid i32, cpu i32, group i32, flags u64) i32 {
	return i32(C.syscall(C.SYS_perf_event_open, attr, i64(pid), i64(cpu), i64(group), flags))
}

fn read_count(fd i32) u64 {
	mut count := u64(0)
	if unsafe { C.read(fd, &count, sizeof(u64)) } != i64(sizeof(u64)) { fail(1) }
	return count
}

fn do_ioctl(fd i32, request u64) {
	if C.ioctl(fd, request, u64(0)) != 0 { fail(2) }
}

fn clock_ns(which i32) u64 {
	mut sample := C.timespec{}
	if unsafe { C.clock_gettime(which, &sample) } != 0 { fail(3) }
	return u64(sample.tv_sec) * 1000000000 + u64(sample.tv_nsec)
}

fn burn() {
	end := clock_ns(C.CLOCK_THREAD_CPUTIME_ID) + 20000000
	deadline := clock_ns(C.CLOCK_MONOTONIC) + 10000000000
	for clock_ns(C.CLOCK_THREAD_CPUTIME_ID) < end {
		if clock_ns(C.CLOCK_MONOTONIC) > deadline { fail(4) }
		for _ in 0 .. 128 { C.syscall(C.SYS_getpid) }
	}
}

fn wait_ok(pid i32) bool {
	mut status := i32(0)
	return unsafe { C.waitpid(pid, &status, 0) == pid && C.WIFEXITED(status) && C.WEXITSTATUS(status) == 0 }
}

fn counter_abi(linux bool) {
	mut attr := Attr{}
	if sizeof(Attr) != 128 || open_event(unsafe { nil }, 0, -1, -1, 0) != -1 || errno() != C.EFAULT { fail(5) }
	attr.size = 8
	if open_event(unsafe { &attr }, 0, -1, -1, 0) != -1 || errno() != C.E2BIG || attr.size < 64 { fail(6) }
	attr.size = 0 // Original ABI shorthand.
	fd := open_event(unsafe { &attr }, 0, -1, -1, cloexec)
	if fd < 0 || C.fcntl(fd, C.F_GETFD) != C.FD_CLOEXEC || read_count(fd) != 0 { fail(7) }
	mut scratch := u64(0)
	if unsafe { C.read(fd, &scratch, 7) } != -1 || errno() != C.ENOSPC { fail(8) }
	if C.ioctl(fd, 0x24ff, u64(0)) != -1 || errno() != C.ENOTTY { fail(9) }
	if open_event(unsafe { &attr }, 0, -1, -1, 1 << 20) != -1 || errno() != C.EINVAL { fail(10) }
	if !linux {
		if open_event(unsafe { &attr }, C.getppid(), -1, -1, 0) != -1 || errno() != C.EACCES { fail(11) }
		attr.period = 1
		if open_event(unsafe { &attr }, 0, -1, -1, 0) != -1 || errno() != C.EOPNOTSUPP { fail(12) }
	}
	duplicate := C.dup(fd)
	if duplicate < 0 || C.fcntl(duplicate, C.F_GETFD) != 0 || C.close(fd) != 0 { fail(13) }
	do_ioctl(duplicate, ioc_enable)
	burn()
	first := read_count(duplicate)
	if first < 15000000 { fail(14) }
	C.usleep(50000)
	if read_count(duplicate) > first + 20000000 { fail(53) }
	do_ioctl(duplicate, ioc_enable)
	burn()
	do_ioctl(duplicate, ioc_disable)
	stopped := read_count(duplicate)
	if stopped < first + 15000000 { fail(15) }
	C.usleep(20000)
	if read_count(duplicate) != stopped { fail(16) }
	child := C.fork()
	if child < 0 { fail(17) }
	if child == 0 {
		if read_count(duplicate) != stopped { fail(18) }
		do_ioctl(duplicate, ioc_reset)
		if read_count(duplicate) != 0 { fail(19) }
		C._exit(0)
	}
	if !wait_ok(child) || read_count(duplicate) != 0 || C.close(duplicate) != 0 { fail(20) }
}

fn counter_metadata(linux bool) {
	// Exercise every layout, including combinations that omit earlier fields.
	mut previous_id := u64(0)
	for flags in 0 .. 32 {
		format := u64(flags)
		if format & format_group != 0 { continue }
		attr := Attr{read_format: format}
		fd := open_event(unsafe { &attr }, 0, -1, -1, 0)
		if fd < 0 { fail(60) }
		mut id := u64(0)
		if unsafe { C.ioctl(fd, ioc_id, &id) } != 0 || id == 0 || id == previous_id { fail(61) }
		previous_id = id
		mut expected := [5]u64{}
		mut words := 1
		for bit in 0 .. 5 {
			flag := u64(1) << bit
			if format & flag != 0 {
				unsafe { expected[words] = if flag == format_id { id } else { u64(0) } }
				words++
			}
		}
		mut values := [u64(7), 7, 7, 7, 7, 7]!
		size := u64(words) * sizeof(u64)
		if unsafe { C.read(fd, nil, 0) } != -1 || errno() != C.ENOSPC { fail(72) }
		if unsafe { C.read(fd, &values[0], size - 1) } != -1 || errno() != C.ENOSPC || values[0] != 7 { fail(62) }
		if unsafe { C.read(fd, &values[0], sizeof(values)) } != i64(size) || unsafe { values[words] != 7 } { fail(63) }
		for i in 0 .. words {
			if unsafe { values[i] != expected[i] } { fail(64) }
		}
		if C.close(fd) != 0 { fail(65) }
	}
	if !linux {
		group := Attr{read_format: format_group}
		unknown := Attr{read_format: u64(1) << 63}
		if open_event(unsafe { &group }, 0, -1, -1, 0) != -1 || errno() != C.EOPNOTSUPP
			|| open_event(unsafe { &unknown }, 0, -1, -1, 0) != -1 || errno() != C.EOPNOTSUPP { fail(66) }
	}
	attr := Attr{read_format: format_enabled | format_running | format_id | format_lost}
	fd := open_event(unsafe { &attr }, 0, -1, -1, 0)
	duplicate := C.dup(fd)
	if fd < 0 || duplicate < 0 { fail(67) }
	mut id := u64(0)
	if unsafe { C.ioctl(duplicate, ioc_id, &id) } != 0 || id == 0 || id == previous_id
		|| C.ioctl(duplicate, ioc_id, u64(1)) != -1 || errno() != C.EFAULT { fail(68) }
	do_ioctl(fd, ioc_enable)
	burn()
	do_ioctl(duplicate, ioc_disable)
	mut values := [5]u64{}
	if unsafe { C.read(fd, &values[0], sizeof(values)) } != i64(sizeof(values))
		|| values[0] < 15000000 || values[1] < 15000000 || values[1] != values[2]
		|| values[3] != id || values[4] != 0 { fail(69) }
	stopped := values[1]
	do_ioctl(fd, ioc_reset)
	if unsafe { C.read(duplicate, &values[0], sizeof(values)) } != i64(sizeof(values))
		|| values[0] != 0 || values[1] != stopped || values[2] != stopped || values[3] != id { fail(70) }
	do_ioctl(duplicate, ioc_enable)
	burn()
	do_ioctl(fd, ioc_reset)
	burn()
	do_ioctl(fd, ioc_disable)
	if unsafe { C.read(duplicate, &values[0], sizeof(values)) } != i64(sizeof(values))
		|| values[0] < 15000000 || values[1] < stopped + values[0] + 10000000
		|| values[1] != values[2] || values[3] != id || values[4] != 0
		|| C.close(fd) != 0 || C.close(duplicate) != 0 { fail(71) }
	C.puts(c'PERF TASK CLOCK: PASS READ FORMAT AND ID')
}

fn worker(context voidptr) voidptr {
	attr := Attr{flags: 0}
	tid := i32(C.syscall(C.SYS_gettid))
	fd := open_event(unsafe { &attr }, tid, -1, -1, cloexec)
	if fd < 0 { fail(21) }
	burn()
	unsafe { *&i32(context) = fd }
	return unsafe { nil }
}

fn final_count() {
	mut fd := i32(-1)
	mut worker_id := C.pthread_t{}
	if unsafe { C.pthread_create(&worker_id, nil, worker, &fd) != 0 || C.pthread_join(worker_id, nil) != 0 } || fd < 0 { fail(22) }
	final := read_count(fd)
	burn()
	if final < 15000000 || read_count(fd) != final { fail(23) }
	do_ioctl(fd, ioc_reset)
	if read_count(fd) != 0 || C.close(fd) != 0 { fail(24) }
}

fn sleep_for_switches(times int) {
	for _ in 0 .. times {
		if C.usleep(5000) != 0 { fail(91) }
	}
}

fn thread_switches() u64 {
	mut usage := C.rusage{}
	if unsafe { C.getrusage(1, &usage) } != 0 { fail(73) } // Linux RUSAGE_THREAD.
	return u64(usage.ru_nvcsw) + u64(usage.ru_nivcsw)
}

fn read_switches(fd i32) ContextSample {
	mut sample := ContextSample{}
	if unsafe { C.read(fd, &sample, sizeof(ContextSample)) } != i64(sizeof(ContextSample)) { fail(74) }
	return sample
}

fn context_switch_counter() {
	attr := Attr{config: count_context_switches, read_format: format_enabled | format_running}
	fd := open_event(unsafe { &attr }, 0, -1, -1, 0)
	if fd < 0 { fail(75) }
	duplicate := C.dup(fd)
	if duplicate < 0 { fail(76) }
	sleep_for_switches(4)
	initial := read_switches(duplicate)
	if initial.count != 0 || initial.enabled != 0 || initial.running != 0 { fail(77) }
	do_ioctl(duplicate, ioc_enable)
	before := thread_switches()
	sleep_for_switches(8)
	switches := thread_switches() - before
	do_ioctl(fd, ioc_disable)
	stopped := read_switches(fd)
	if switches < 8 || stopped.count < switches || stopped.count > switches + 8
		|| stopped.enabled == 0 || stopped.enabled != stopped.running { fail(78) }
	sleep_for_switches(4)
	if read_switches(duplicate) != stopped { fail(79) }
	child := C.fork()
	if child < 0 { fail(80) }
	if child == 0 {
		sleep_for_switches(3)
		if read_switches(duplicate) != stopped { fail(81) }
		do_ioctl(duplicate, ioc_reset)
		C._exit(0)
	}
	if !wait_ok(child) { fail(82) }
	reset := read_switches(fd)
	if reset.count != 0 || reset.enabled != stopped.enabled || reset.running != stopped.running { fail(83) }
	do_ioctl(fd, ioc_enable)
	sleep_for_switches(5)
	do_ioctl(duplicate, ioc_disable)
	restarted := read_switches(fd)
	if restarted.count < 5 || restarted.enabled <= stopped.enabled
		|| restarted.enabled != restarted.running || C.close(duplicate) != 0 || C.close(fd) != 0 { fail(84) }
}

fn context_worker(context voidptr) voidptr {
	attr := Attr{config: count_context_switches, flags: 0}
	tid := i32(C.syscall(C.SYS_gettid))
	fd := open_event(unsafe { &attr }, tid, -1, -1, cloexec)
	if fd < 0 { fail(85) }
	sleep_for_switches(8)
	unsafe { *&i32(context) = fd }
	return unsafe { nil }
}

fn final_switch_count() {
	mut fd := i32(-1)
	mut worker_id := C.pthread_t{}
	if unsafe { C.pthread_create(&worker_id, nil, context_worker, &fd) != 0
		|| C.pthread_join(worker_id, nil) != 0 } || fd < 0 { fail(86) }
	final := read_count(fd)
	sleep_for_switches(4)
	if final < 8 || read_count(fd) != final { fail(87) }
	do_ioctl(fd, ioc_reset)
	if read_count(fd) != 0 || C.close(fd) != 0 { fail(88) }
}

fn usage_faults() FaultCounts {
	mut usage := C.rusage{}
	if unsafe { C.getrusage(C.RUSAGE_THREAD, &usage) } != 0 { fail(92) }
	return FaultCounts{minor: u64(usage.ru_minflt), major: u64(usage.ru_majflt)}
}

fn fault_mapping(fd i32, page uint) {
	// Vinix demand-fills large reservations on both architectures.
	length := if fd < 0 { uint(64 * 1024 * 1024) } else { fault_file_bytes }
	flags := if fd < 0 { C.MAP_PRIVATE | C.MAP_ANONYMOUS } else { C.MAP_PRIVATE }
	prot := if fd < 0 { C.PROT_READ | C.PROT_WRITE } else { C.PROT_READ }
	ptr := unsafe { C.mmap(nil, length, prot, flags, fd, 0) }
	if ptr == voidptr(C.MAP_FAILED) { fail(93) }
	unsafe {
		bytes := &u8(ptr)
		if fd < 0 {
			for index in 0 .. 32 { bytes[uint(index) * page] = u8(index + 1) }
		} else {
			for offset := uint(0); offset < length; offset += page {
				if bytes[offset] != u8(0x57) { fail(94) }
			}
		}
	}
	if C.munmap(ptr, length) != 0 { fail(95) }
}

fn fault_counts(minor i32, major i32) FaultCounts {
	return FaultCounts{minor: read_count(minor), major: read_count(major)}
}

fn measure_faults(minor i32, major i32, fd i32, page uint) FaultCounts {
	do_ioctl(minor, ioc_reset)
	do_ioctl(major, ioc_reset)
	do_ioctl(minor, ioc_enable)
	do_ioctl(major, ioc_enable)
	before := usage_faults()
	fault_mapping(fd, page)
	after := usage_faults()
	do_ioctl(minor, ioc_disable)
	do_ioctl(major, ioc_disable)
	counts := fault_counts(minor, major)
	minor_delta := after.minor - before.minor
	major_delta := after.major - before.major
	if counts.minor < minor_delta || counts.minor > minor_delta + 4 || counts.major != major_delta {
		C.printf(c'fault perf/rusage mismatch minor=%lu/%lu major=%lu/%lu\n', counts.minor, minor_delta,
			counts.major, major_delta)
		fail(96)
	}
	return counts
}

fn warm_fault_file(file i32) {
	mut data := [8192]u8{}
	for offset := i64(0); offset < i64(fault_file_bytes); offset += i64(sizeof(data)) {
		if unsafe { C.pread(file, &data[0], sizeof(data), offset) } != i64(sizeof(data))
			|| data[0] != 0x57 { fail(109) }
	}
}

fn page_fault_counters(file i32) {
	native_page := C.sysconf(C._SC_PAGESIZE)
	if native_page < 4096 || native_page > 65536 { fail(97) }
	page := uint(native_page)
	minor_attr := Attr{config: count_minor_faults}
	major_attr := Attr{config: count_major_faults}
	minor := open_event(unsafe { &minor_attr }, 0, -1, -1, 0)
	major := open_event(unsafe { &major_attr }, 0, -1, -1, 0)
	if minor < 0 || major < 0 { fail(98) }
	fault_mapping(-1, page)
	if fault_counts(minor, major) != FaultCounts{} { fail(99) }
	anonymous := measure_faults(minor, major, -1, page)
	fault_mapping(-1, page)
	if anonymous.minor < 32 || anonymous.major != 0 || fault_counts(minor, major) != anonymous { fail(100) }
	C.printf(c'PERF SOFTWARE EVENTS: ANONYMOUS minor=%lu major=%lu\n', anonymous.minor, anonymous.major)
	if file >= 0 {
		if C.posix_fadvise(file, 0, 0, C.POSIX_FADV_DONTNEED) != 0 { fail(101) }
		cold := measure_faults(minor, major, file, page)
		warm_fault_file(file)
		warm := measure_faults(minor, major, file, page)
		C.printf(c'PERF SOFTWARE EVENTS: FILE cold minor=%lu major=%lu, warm minor=%lu major=%lu\n',
			cold.minor, cold.major, warm.minor, warm.major)
		if cold.major == 0 || warm.minor == 0 || warm.major != 0 { fail(102) }
		C.puts(c'PERF SOFTWARE EVENTS: PASS MAJOR FAULTS')
	}
	if C.close(minor) != 0 || C.close(major) != 0 { fail(103) }
	C.puts(c'PERF SOFTWARE EVENTS: PASS MINOR FAULTS')
}

fn prepare_fault_file(linux bool) i32 {
	mut fs := C.statfs{}
	if unsafe { C.statfs(c'/root', &fs) } != 0 || fs.f_type != 0xef53 {
		if linux { fail(104) }
		return -1
	}
	fd := C.open(fault_file, C.O_CREAT | C.O_EXCL | C.O_RDWR | C.O_CLOEXEC, 0o600)
	if fd < 0 { fail(105) }
	mut data := [8192]u8{}
	unsafe { C.memset(&data[0], 0x57, sizeof(data)) }
	for _ in 0 .. int(fault_file_bytes / sizeof(data)) {
		if unsafe { C.write(fd, &data[0], sizeof(data)) } != i64(sizeof(data)) { fail(106) }
	}
	if C.fsync(fd) != 0 || C.posix_fadvise(fd, 0, 0, C.POSIX_FADV_RANDOM) != 0 { fail(107) }
	return fd
}

fn exec_with_clock() {
	attr := Attr{flags: 0}
	fd := open_event(unsafe { &attr }, 0, -1, -1, 0)
	if fd < 0 || C.dup2(fd, continuation_fd) != continuation_fd
		|| C.fcntl(fd, C.F_DUPFD_CLOEXEC, discarded_fd) != discarded_fd || C.close(fd) != 0 { fail(26) }
	switch_attr := Attr{config: count_context_switches, flags: 0}
	switch_fd := open_event(unsafe { &switch_attr }, 0, -1, -1, 0)
	if switch_fd < 0 || C.dup2(switch_fd, switch_continuation_fd) != switch_continuation_fd
		|| C.close(switch_fd) != 0 { fail(89) }
	sleep_for_switches(4)
	unsafe {
		argv := [c'/sbin/init', c'--perf-exec', &char(nil)]!
		C.execv(c'/sbin/init', voidptr(&argv[0]))
	}
	fail(27)
}

fn exec_worker(_ voidptr) voidptr {
	exec_with_clock()
	return unsafe { nil }
}

fn exec_counter(from_worker bool) {
	child := C.fork()
	if child < 0 { fail(25) }
	if child == 0 {
		if !from_worker { exec_with_clock() }
		mut worker_id := C.pthread_t{}
		if unsafe { C.pthread_create(&worker_id, nil, exec_worker, nil) } != 0 { fail(54) }
		unsafe { C.pthread_join(worker_id, nil) }
		fail(55)
	}
	if !wait_ok(child) { fail(28) }
}

fn replace_fd(fd i32) {
	if C.syscall(C.SYS_dup3, i64(fd), i64(replaced_fd), i64(0)) != i64(replaced_fd) { fail(36) }
}

fn replacing_worker(argument voidptr) voidptr {
	mut context := unsafe { &ReplaceContext(argument) }
	attr := Attr{}
	for _ in 0 .. replacements {
		fd := open_event(unsafe { &attr }, 0, -1, -1, 0)
		if fd < 0 { fail(37) }
		replace_fd(fd)
		if C.close(fd) != 0 { fail(38) }
		C.pthread_barrier_wait(unsafe { &context.ready })
		// This drops the last event reference while replacing the FD number.
		replace_fd(context.fallback)
	}
	return unsafe { nil }
}

fn concurrent_replace() {
	fallback := C.open(c'/sbin/init', C.O_RDONLY)
	if fallback < 0 { fail(39) }
	replace_fd(fallback)
	first := C.open(c'/proc/self/fd/55', C.O_RDONLY)
	if first < 0 || C.close(first) != 0 { fail(40) }
	mut context := ReplaceContext{fallback: fallback}
	if C.pthread_barrier_init(unsafe { &context.ready }, unsafe { nil }, 2) != 0 { fail(58) }
	mut worker_id := C.pthread_t{}
	if unsafe { C.pthread_create(&worker_id, nil, replacing_worker, &context) } != 0 { fail(41) }
	mut regular_targets := 0
	for index in 0 .. 500 {
		if index < replacements { C.pthread_barrier_wait(unsafe { &context.ready }) }
		// The anonymous event has no filesystem node. Exercise the lookup
		// during replacement and check that both threads make progress.
		fd := C.open(c'/proc/self/fd/55', C.O_RDONLY)
		if fd >= 0 {
			if C.close(fd) != 0 { fail(42) }
			regular_targets++
		}
	}
	if unsafe { C.pthread_join(worker_id, nil) } != 0 || C.pthread_barrier_destroy(unsafe { &context.ready }) != 0 { fail(44) }
	last := C.open(c'/proc/self/fd/55', C.O_RDONLY)
	if last < 0 || C.close(last) != 0 || C.close(replaced_fd) != 0 || C.close(fallback) != 0 { fail(43) }
	C.printf(c'PERF TASK CLOCK: 400 replacements, 500 procfs lookups, %d regular targets\n', regular_targets)
}

fn slab_snapshot() SlabCounts {
	mut input := [4096]u8{}
	fd := C.open(c'/proc/slabinfo', C.O_RDONLY)
	if fd < 0 { fail(45) }
	used := unsafe { C.read(fd, &input[0], input.len - 1) }
	if used <= 0 || used >= input.len - 1 || C.close(fd) != 0 { fail(46) }
	mut counts := SlabCounts{}
	for index in 1 .. int(used) {
		if unsafe { input[index - 1] != `\n` || input[index] != `s` } { continue }
		mut size := u64(0)
		mut live := u64(0)
		if counts.count >= slab_classes || unsafe { C.sscanf(&char(&input[index]), c'size-%*u %lu %lu', &size, &live) } != 2 || size == 0 {
			fail(47)
		}
		unsafe {
			counts.sizes[counts.count] = size
			counts.live[counts.count] = live
		}
		counts.count++
	}
	if counts.count !in [14, slab_classes] { fail(48) }
	return counts
}

fn churn(count int) {
	mut attr := Attr{}
	for i in 0 .. count {
		attr.config = match i & 3 {
			0 { u64(1) }
			1 { count_context_switches }
			2 { count_minor_faults }
			else { count_major_faults }
		}
		fd := open_event(unsafe { &attr }, 0, -1, -1, 0)
		if fd < 0 { fail(49) }
		duplicate := C.dup(fd)
		if duplicate < 0 { fail(50) }
		do_ioctl(duplicate, ioc_enable)
		read_count(duplicate)
		do_ioctl(duplicate, ioc_reset)
		if C.close(fd) != 0 || C.close(duplicate) != 0 { fail(51) }
	}
}

fn measure_churn() {
	churn(32)
	before := slab_snapshot()
	churn(512)
	after := slab_snapshot()
	if before.count != after.count { fail(56) }
	for index in 0 .. before.count {
		size := unsafe { before.sizes[index] }
		if size != unsafe { after.sizes[index] } { fail(57) }
		old := unsafe { before.live[index] }
		live := unsafe { after.live[index] }
		C.printf(c'PERF TASK CLOCK SLAB: size=%lu live=%lu/%lu\n', size, old, live)
		if live > old + 8 { fail(52) }
	}
}

fn prepare_linux() {
	if unsafe { C.mount(c'proc', c'/proc', c'proc', 0, nil) } != 0 && errno() != C.EBUSY { fail(29) }
	fd := C.open(c'/proc/sys/kernel/perf_event_paranoid', C.O_WRONLY)
	if fd < 0 || C.write(fd, c'0\n', 2) != 2 || C.close(fd) != 0 { fail(30) }
}

@[export: 'main']
pub fn run(argc i32, argv &&char) i32 {
	if argc == 2 && unsafe { C.strcmp(argv[1], c'--perf-exec') == 0 } {
		if C.fcntl(discarded_fd, C.F_GETFD) != -1 || errno() != C.EBADF { fail(31) }
		before := read_count(continuation_fd)
		switches := read_count(switch_continuation_fd)
		burn()
		if read_count(continuation_fd) < before + 15000000 { fail(32) }
		sleep_for_switches(6)
		if switches < 4 || read_count(switch_continuation_fd) < switches + 6 { fail(90) }
		return 0
	}
	linux := argc == 2 && unsafe { C.strcmp(argv[1], c'--linux-control') == 0 }
	if linux { prepare_linux() }
	file := prepare_fault_file(linux)
	if !linux && file >= 0 {
		C.puts(c'ACCOUNTING START')
		unsafe { C.fflush(nil) }
	}
	child := C.fork()
	if child < 0 { fail(33) }
	if child == 0 {
		if unsafe { C.setgroups(0, nil) } != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0
			|| C.getuid() != 1000 || C.getgid() != 1000 { fail(34) }
		counter_abi(linux)
		counter_metadata(linux)
		final_count()
		context_switch_counter()
		final_switch_count()
		page_fault_counters(file)
		exec_counter(false)
		exec_counter(true)
		C.puts(c'PERF SOFTWARE EVENTS: PASS CONTEXT SWITCHES')
		if !linux {
			concurrent_replace()
			measure_churn()
		}
		unsafe { C.fflush(nil) }
		C._exit(0)
	}
	if !wait_ok(child) { fail(35) }
	if file >= 0 {
		if C.close(file) != 0 || C.unlink(fault_file) != 0 { fail(108) }
		C.sync()
	}
	C.puts(c'PERF TASK CLOCK: PASS UID/GID 1000')
	if !linux && file >= 0 { C.puts(c'ACCOUNTING DONE pass ino=0') }
	unsafe { C.fflush(nil) }
	if linux {
		C.syscall(C.SYS_reboot, u64(0xfee1dead), u64(672274793), u64(0x4321fedc), u64(0))
		return 1
	}
	for { C.pause() }
	return 0
}
