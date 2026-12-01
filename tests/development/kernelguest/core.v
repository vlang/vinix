// SPDX-License-Identifier: GPL-2.0-or-later
module kernelguest

#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/mount.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <unistd.h>

struct C.utsname {
	sysname [65]char
}

struct C.stat {
	st_dev u64
}

fn C.access(&char, i32) i32
fn C.chmod(&char, u32) i32
fn C.chown(&char, u32, u32) i32
fn C.close(i32) i32
fn C.dup2(i32, i32) i32
fn C.execv(&char, &&char) i32
fn C.fflush(voidptr) i32
fn C.fork() i32
fn C.getgid() u32
fn C.getuid() u32
fn C.mkdir(&char, u32) i32
fn C.mount(&char, &char, &char, uint, voidptr) i32
fn C.open(&char, i32, ...) i32
fn C.pause() i32
fn C.printf(&char, ...) i32
fn C.read(i32, voidptr, u64) i64
fn C.setgid(u32) i32
fn C.setgroups(u64, voidptr) i32
fn C.setuid(u32) i32
fn C.snprintf(&char, uint, &char, ...) i32
fn C.stat(&char, &C.stat) i32
fn C.strcmp(&char, &char) i32
fn C.sync()
fn C.uname(&C.utsname) i32
fn C.waitpid(i32, &i32, i32) i32
fn C.__errno_location() &i32
fn C._exit(i32)

fn check(condition bool, phase &char) {
	if !condition {
		unsafe { C.printf(c'KERNEL SELFHOST FAIL %s errno=%d\n', phase, *C.__errno_location()) }
		unsafe { C.fflush(nil) }
		C._exit(1)
	}
}

fn start_command(argv &&char, output &char) i32 {
	unsafe {
		pid := C.fork()
		if pid == 0 {
			if output != nil {
				fd := C.open(output, C.O_WRONLY | C.O_CREAT | C.O_EXCL, u32(0o600))
				check(fd >= 0 && C.dup2(fd, C.STDOUT_FILENO) == C.STDOUT_FILENO
					&& C.close(fd) == 0, c'capture output')
			}
			C.execv(argv[0], argv)
			C.printf(c'KERNEL SELFHOST EXEC ERROR %s errno=%d\n', argv[0], *C.__errno_location())
			C.fflush(nil)
			C._exit(127)
		}
		return pid
	}
}

fn wait_command(pid i32) i32 {
	if pid < 0 { return -1 }
	mut status := i32(-1)
	for {
		if C.waitpid(pid, unsafe { &status }, 0) == pid { return status }
		if unsafe { *C.__errno_location() } != C.EINTR { return -1 }
	}
	return -1
}

fn command_status(argv &&char, output &char) i32 {
	pid := start_command(argv, output)
	check(pid >= 0, c'fork')
	status := wait_command(pid)
	check(status >= 0, c'wait command')
	return status
}

fn command(argv &&char, output &char) {
	unsafe { check(command_status(argv, output) == 0, argv[1]) }
}

fn copy_evidence(source &char, target &char) {
	unsafe {
		argv := [c'/bin/busybox', c'cp', source, target, &char(nil)]!
		command(&&char(voidptr(&argv[0])), nil)
	}
}

fn build_evidence(run i32, name &char, suffix &char, required bool) {
	unsafe {
		mut source := [128]char{}
		mut target := [128]char{}
		source_len := C.snprintf(&source[0], source.len, c'/tmp/developer/%c/%s', run, name)
		target_len := C.snprintf(&target[0], target.len, c'/root/%c.%s', run, suffix)
		check(source_len > 0 && source_len < source.len && target_len > 0 && target_len < target.len,
			c'evidence paths')
		if required || C.access(&source[0], C.F_OK) == 0 { copy_evidence(&source[0], &target[0]) }
	}
}

fn start_workspace(output &char) i32 {
	unsafe {
		C.printf(c'KERNEL SELFHOST BUILD %s\n', output)
		C.fflush(nil)
		build := [c'/usr/bin/vinix-build', c'build', c'/root/kernel-plan.json', output, &char(nil)]!
		return start_command(&&char(voidptr(&build[0])), nil)
	}
}

fn collect_workspace(index int, status i32) {
	label := i32(`a`) + index
	build_evidence(label, c'receipt.json', c'json', status == 0)
	build_evidence(label, c'kernel.log', c'log', status == 0)
	$if amd64 {
		build_evidence(label, c'sampler-build.log', c'sampler-build.log', status == 0)
		build_evidence(label, c'sampler-source.log', c'sampler-source.log', status == 0)
		build_evidence(label, c'work/tests/native-generators/kernel-sampler', c'sampler-bin', status == 0)
		build_evidence(label, c'work/kernel/obj/heap_benchmark.c', c'sampler.c', status == 0)
	}
	if status == 0 {
		if index == 0 {
			copy_evidence(c'/tmp/developer/a/work/kernel/bin/vinix', c'/root/vinix-a')
		} else {
			copy_evidence(c'/tmp/developer/b/work/kernel/bin/vinix', c'/root/vinix-b')
		}
	}
	C.sync()
}

fn developer() {
	unsafe {
		check(C.setgroups(0, nil) == 0 && C.setgid(1000) == 0 && C.setuid(1000) == 0
			&& C.getuid() == 1000 && C.getgid() == 1000, c'developer credentials')
		fd := C.open(c'/source.sha256', C.O_RDONLY)
		mut hash := [65]char{}
		check(fd >= 0 && C.read(fd, &hash[0], 64) == 64 && C.close(fd) == 0, c'source hash')
		binutils := $if amd64 {
			c'/usr/x86_64-alpine-linux-musl/bin'
		} $else {
			c'/usr/aarch64-alpine-linux-musl/bin'
		}
		mut plan := [c'/usr/bin/vinix-build', c'kernel-plan', c'--arch', c'x86_64', c'/source', &hash[0], c'/usr/lib/vlang',
			c'/usr/libexec/gcc', c'/usr/lib/gcc', c'/usr/include', c'/lib',
			binutils, c'/usr/lib/libbfd-2.43.1.so',
			c'/usr/lib/libopcodes-2.43.1.so', c'/usr/lib/libctf.so.0', c'/usr/lib/libjansson.so.4',
			c'/usr/lib/libisl.so.23', c'/usr/lib/libmpc.so.3', c'/usr/lib/libmpfr.so.6',
			c'/usr/lib/libgmp.so.10', c'/usr/lib/libz.so.1', c'/usr/lib/libzstd.so.1',
			c'/usr/lib/libsframe.so.1', &char(nil)]!
		$if !amd64 {
			// Preserve the implicit ARM64 CLI used by the earlier staged runner.
			for i in 2 .. plan.len - 2 { plan[i] = plan[i + 2] }
		}
		C.printf(c'KERNEL SELFHOST PLAN uid=%u gid=%u\n', C.getuid(), C.getgid())
		C.fflush(nil)
		command(&&char(voidptr(&plan[0])), c'/root/kernel-plan.json')
		workspaces := [c'/tmp/developer/a', c'/tmp/developer/b']!
		$if amd64 {
			mut pids := [2]i32{}
			for i, output in workspaces { pids[i] = start_workspace(output) }
			mut statuses := [2]i32{}
			for i, pid in pids { statuses[i] = wait_command(pid) }
			mut passed := true
			for i, status in statuses {
				collect_workspace(i, status)
				passed = passed && status == 0
			}
			check(passed, c'build')
		} $else {
			for i, output in workspaces {
				status := wait_command(start_workspace(output))
				collect_workspace(i, status)
				check(status == 0, c'build')
			}
		}
	}
}

fn evidence_disk() bool {
	mut root := C.stat{}
	mut volume := C.stat{}
	return C.stat(c'/', unsafe { &root }) == 0 && C.stat(c'/root', unsafe { &volume }) == 0
		&& root.st_dev != volume.st_dev
}

@[export: 'main']
pub fn run() i32 {
	mut host := C.utsname{}
	check(C.uname(unsafe { &host }) == 0 && C.strcmp(unsafe { &host.sysname[0] }, c'Vinix') == 0,
		c'kernel identity')
	unsafe {
		if C.access(c'/reboot-only', C.F_OK) == 0 {
			C.printf(c'KERNEL SELFHOST REBOOT PASS\n')
		} else {
			check(C.mkdir(c'/tmp/developer', 0o700) == 0 && C.chown(c'/tmp/developer', 1000, 1000) == 0,
				c'developer workspace')
			$if amd64 {
				check(C.mount(c'/dev/sd0', c'/root', c'ext2', 0, nil) == 0, c'mount evidence disk')
			}
			check(evidence_disk() && C.chown(c'/root', 1000, 1000) == 0
				&& C.chmod(c'/root', 0o700) == 0,
				c'evidence disk')
			pid := C.fork()
			check(pid >= 0, c'fork developer')
			if pid == 0 {
				developer()
				C._exit(0)
			}
			mut status := i32(-1)
			check(C.waitpid(pid, &status, 0) == pid && status == 0, c'developer workflow')
			C.sync()
			C.printf(c'KERNEL SELFHOST PASS\n')
		}
		C.fflush(nil)
		for { C.pause() }
	}
	return 0
}
