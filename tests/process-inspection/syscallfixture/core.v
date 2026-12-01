// SPDX-License-Identifier: GPL-2.0-or-later
module syscallfixture

#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

struct C.pthread_t {}

fn C.open(&char, i32, ...) i32
fn C.read(i32, voidptr, uint) i64
fn C.pread(i32, voidptr, uint, i64) i64
fn C.write(i32, voidptr, uint) i64
fn C.close(i32) i32
fn C.pipe(&i32) i32
fn C.dup2(i32, i32) i32
fn C.fork() i32
fn C.execv(&char, voidptr) i32
fn C.waitpid(i32, &i32, i32) i32
fn C.WIFEXITED(i32) bool
fn C.WEXITSTATUS(i32) i32
fn C.setgroups(uint, voidptr) i32
fn C.setgid(u32) i32
fn C.setuid(u32) i32
fn C.getpid() i32
fn C.prctl(i32, ...) i32
fn C.syscall(i64, ...) i64
fn C.pthread_create(&C.pthread_t, voidptr, fn (voidptr) voidptr, voidptr) i32
fn C.pthread_join(C.pthread_t, voidptr) i32
fn C.__errno_location() &i32
fn C._exit(i32)
fn C.strcmp(&char, &char) i32
fn C.strtoull(&char, &&char, i32) u64
fn C.snprintf(&char, uint, &char, ...) i32
fn C.printf(&char, ...) i32
fn C.puts(&char) i32
fn C.fflush(voidptr) i32
fn C.usleep(u32) i32
fn C.pause() i32

const command_fd = 40
const report_fd = 41
const arg4 = u64(0x1144556677889900)
const arg5 = u64(0x2299aabbccdd7711)
const arg6 = u64(0x33ddee1122338822)

struct BlockTarget {
	gate   i32
	report i32
}

struct BlockReport {
	addr u64
	tid  i32
}

fn fail(stage i32) {
	unsafe {
		C.printf(c'FAIL: syscall snapshot stage=%d errno=%d\n', stage, *C.__errno_location())
		C.fflush(nil)
		C._exit(1)
	}
}

fn block_in_read(gate i32, report i32) u8 {
	unsafe {
		mut command := u8(0)
		ready := BlockReport{ addr: u64(&command), tid: i32(C.syscall(C.SYS_gettid)) }
		if C.write(report, &ready, sizeof(BlockReport)) != sizeof(BlockReport) { fail(1) }
		if C.syscall(C.SYS_read, i64(gate), &command, u64(1), arg4, arg5, arg6) != 1 { fail(2) }
		return command
	}
}

fn run_target() {
	if block_in_read(command_fd, report_fd) != `d` { fail(3) }
	unsafe {
		if C.prctl(C.PR_SET_DUMPABLE, u64(0), u64(0), u64(0), u64(0)) != 0 { fail(4) }
		if block_in_read(command_fd, report_fd) != `e` { fail(5) }
		argv := [c'/sbin/init', c'--sample-target', &char(nil)]!
		C.execv(c'/sbin/init', voidptr(&argv[0]))
	}
	fail(6)
}

fn open_snapshot(pid i32, tid i32) i32 {
	unsafe {
		mut path := [100]char{}
		if tid == 0 {
			C.snprintf(&path[0], sizeof(path), c'/proc/%d/syscall', pid)
		} else {
			C.snprintf(&path[0], sizeof(path), c'/proc/%d/task/%d/syscall', pid, tid)
		}
		fd := C.open(&path[0], C.O_RDONLY)
		if fd < 0 { fail(7) }
		return fd
	}
}

// Read in one operation at offset zero. Poisoned output makes denied reads
// distinguishable from short or partial writes.
fn denied(fd i32, code i32) bool {
	unsafe {
		mut data := [8]u8{init: 0xa5}
		return C.pread(fd, &data[0], sizeof(data), 0) == -1 && *C.__errno_location() == code
			&& data[0] == 0xa5 && data[7] == 0xa5
	}
}

fn sample(fd i32, gate i32, addr u64, own bool) bool {
	unsafe {
		for _ in 0 .. 1000 {
			mut data := [180]char{}
			// Self reports the read observing it. Other tasks are sampled at
			// offset zero while they are blocked in their separate read.
			n := if own {
				C.read(fd, &data[0], sizeof(data) - 1)
			} else {
				C.pread(fd, &data[0], sizeof(data) - 1, 0)
			}
			if n <= 0 { return false }
			if C.strcmp(&data[0], c'running\n') == 0 && !own {
				C.usleep(1000)
				continue
			}
			mut cursor := &data[0]
			mut end := &char(nil)
			mut registers := [9]u64{}
			for i in 0 .. 9 {
				registers[i] = C.strtoull(cursor, &end, 0)
				if end == cursor || u8(*end) != if i == 8 { u8(`\n`) } else { u8(` `) } {
					return false
				}
				cursor = end + 1
			}
			if *cursor != 0 || registers[0] != C.SYS_read || registers[1] != u64(gate) {
				return false
			}
			stack_addr := if own { u64(&data[0]) } else { addr }
			if registers[2] != stack_addr || registers[7] == 0 || registers[8] == 0 { return false }
			if registers[7] + 65536 < stack_addr || stack_addr + 65536 < registers[7] {
				return false
			}
			if registers[8] >= u64(1) << 56 { return false }
			return own || (registers[3] == 1 && registers[4] == arg4 && registers[5] == arg5
				&& registers[6] == arg6)
		}
	}
	return false
}

fn read_ready(report i32) BlockReport {
	mut ready := BlockReport{}
	if C.read(report, &ready, sizeof(BlockReport)) != sizeof(BlockReport) || ready.addr == 0 || ready.tid <= 0 {
		fail(8)
	}
	return ready
}

fn send(gate i32, command u8) {
	if C.write(gate, &command, 1) != 1 { fail(9) }
}

fn wait_ok(pid i32) bool {
	mut status := i32(0)
	return C.waitpid(pid, &status, 0) == pid && C.WIFEXITED(status) && C.WEXITSTATUS(status) == 0
}

fn process_sample() {
	unsafe {
		mut gate := [2]i32{}
		mut report := [2]i32{}
		if C.pipe(&gate[0]) != 0 || C.pipe(&report[0]) != 0 { fail(10) }
		pid := C.fork()
		if pid < 0 { fail(11) }
		if pid == 0 {
			C.close(gate[1])
			C.close(report[0])
			if C.dup2(gate[0], command_fd) != command_fd || C.dup2(report[1], report_fd) != report_fd {
				fail(12)
			}
			C.close(gate[0])
			C.close(report[1])
			run_target()
			C._exit(2)
		}
		C.close(gate[0])
		C.close(report[1])
		ready := read_ready(report[0])
		if ready.tid != pid { fail(13) }
		fd := open_snapshot(pid, 0)
		if !sample(fd, command_fd, ready.addr, false) { fail(14) }
		send(gate[1], `d`)
		read_ready(report[0])
		if !denied(fd, C.EPERM) { fail(15) }
		send(gate[1], `e`)
		new_ready := read_ready(report[0])
		if !denied(fd, C.ESRCH) { fail(16) }
		new_fd := open_snapshot(pid, 0)
		if new_ready.tid != pid || !sample(new_fd, command_fd, new_ready.addr, false) { fail(17) }
		send(gate[1], `x`)
		if !wait_ok(pid) || !denied(new_fd, C.ESRCH) { fail(18) }
		C.close(fd)
		C.close(new_fd)
		C.close(gate[1])
		C.close(report[0])
	}
}

fn worker(state voidptr) voidptr {
	unsafe {
		target := &BlockTarget(state)
		if block_in_read(target.gate, target.report) != `x` { fail(19) }
		return nil
	}
}

fn worker_sample() {
	unsafe {
		mut gate := [2]i32{}
		mut report := [2]i32{}
		if C.pipe(&gate[0]) != 0 || C.pipe(&report[0]) != 0 { fail(20) }
		state := BlockTarget{ gate: gate[0], report: report[1] }
		mut worker_thread := C.pthread_t{}
		if C.pthread_create(&worker_thread, nil, worker, &state) != 0 { fail(21) }
		ready := read_ready(report[0])
		if ready.tid == C.getpid() { fail(22) }
		fd := open_snapshot(C.getpid(), ready.tid)
		if !sample(fd, gate[0], ready.addr, false) { fail(23) }
		send(gate[1], `x`)
		if C.pthread_join(worker_thread, nil) != 0 || !denied(fd, C.ESRCH) { fail(24) }
		C.close(fd)
		for owned in [gate[0], gate[1], report[0], report[1]]! { C.close(owned) }
	}
}

@[export: 'main']
pub fn run(argc i32, argv &&char) i32 {
	unsafe {
		if argc == 2 && C.strcmp(argv[1], c'--sample-target') == 0 {
			return if block_in_read(command_fd, report_fd) == `x` { i32(0) } else { i32(2) }
		}
		pid := C.fork()
		if pid < 0 { fail(25) }
		if pid == 0 {
			if C.setgroups(0, nil) != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0
				|| C.prctl(C.PR_SET_DUMPABLE, u64(1), u64(0), u64(0), u64(0)) != 0 {
				fail(26)
			}
			if C.syscall(i64(0x7fffffff)) != -1 || *C.__errno_location() != C.ENOSYS {
				fail(29)
			}
			own := C.open(c'/proc/thread-self/syscall', C.O_RDONLY)
			if own < 0 || !sample(own, own, 0, true) { fail(27) }
			C.close(own)
			process_sample()
			worker_sample()
			C._exit(0)
		}
		if !wait_ok(pid) { fail(28) }
		C.puts(c'VINIX SYSCALL SNAPSHOT: PASS')
		C.fflush(nil)
		for { C.pause() }
	}
	return 0
}
