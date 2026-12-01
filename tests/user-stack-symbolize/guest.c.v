// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time

#include <fcntl.h>
#include <unistd.h>

fn C.fork() int
fn C.pipe(&i32) int
fn C.pause() int
fn C._exit(int)

@[noinline]
fn stack_fixture_block(fd int) {
	mut byte := u8(0)
	address := &byte
	descriptor := u64(fd)
	// Place the blocked syscall PC inside this known function on each ISA.
	$if arm64 {
		asm volatile arm64 {
			mov x0, descriptor
			mov x1, address
			mov x2, 1
			mov x8, 63
			svc 0
			nop
			; ; r (descriptor) r (address)
			; x0 x1 x2 x8 memory
		}
	} $else $if amd64 {
		asm volatile amd64 {
			mov rdi, descriptor
			mov rsi, address
			mov rdx, 1
			mov rax, 0
			syscall
			nop
			; ; r (descriptor) r (address)
			; rdi rsi rdx rax rcx r11 memory
		}
	}
}

fn emit(label string, data string) {
	println('HWTEST ${label} ${data.bytes().hex()}')
	flush_stdout()
}

fn sample(pid int) ! {
	for _ in 0 .. 30 {
		before := os.read_file('/proc/${pid}/maps')!
		mut child := os.new_process('/usr/bin/vinix-diagnostics')
		defer { child.close() }
		child.set_args(['stack', pid.str()])
		child.set_redirect_stdio_merged()
		child.run()
		output := child.stdout_slurp()
		child.wait()
		after := os.read_file('/proc/${pid}/maps')!
		if child.code != 0 { return error('production stack command: ${output.trim_space()}') }
		if before == after && after.contains('/sbin/init') && output.contains('"sampled"') {
			emit('STACK', output)
			emit('MAPS', after)
			return
		}
		time.sleep(40 * time.millisecond)
	}
	return error('no stable blocked stack in the PIE fixture')
}

fn exercise() ! {
	mut pipe := [2]i32{}
	if C.pipe(&pipe[0]) != 0 { return error('could not make a fixture pipe') }
	pid := C.fork()
	if pid == 0 {
		C.close(pipe[1])
		stack_fixture_block(pipe[0])
		C._exit(0)
	}
	C.close(pipe[0])
	defer { C.close(pipe[1]) }
	if pid < 0 { return error('could not fork blocked fixture child') }
	sample(pid)!
}

fn main() {
	$if amd64 {
		fd := C.open(c'/dev/com1', C.O_WRONLY)
		if fd >= 0 {
			C.dup2(fd, 1)
			C.dup2(fd, 2)
			C.close(fd)
		}
	}
	println('HWTEST START user-stack-symbolize')
	flush_stdout()
	exercise() or {
		println('HWTEST FAIL user-stack-symbolize: ${err.msg()}')
		flush_stdout()
		C._exit(1)
	}
	println('HWTEST PASS user-stack-symbolize')
	flush_stdout()
	for { C.pause() }
}
