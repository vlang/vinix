// SPDX-License-Identifier: GPL-2.0-or-later
@[translated]
module applecore

fn C.vinit_syscall(number i64, arg0 i64, arg1 i64, arg2 i64, arg3 i64, arg4 i64) i64

struct Delay {
	seconds     u64
	nanoseconds u64
}

fn announce(message &char) {
	mut length := i64(0)
	for unsafe { message[length] } != 0 {
		length++
	}
	C.vinit_syscall(64, 1, i64(message), length, 0, 0) // write
}

@[export: 'vinix_fdt_init']
fn init_console() {
	// The kernel has already opened its serial and framebuffer console as fd 1.
	announce(c'\nVinix ARM64 userspace started.\n')
	framebuffer := C.vinit_syscall(56, -100, i64(c'/dev/fb0'), 0, 0, 0) // openat
	if framebuffer >= 0 {
		C.vinit_syscall(57, framebuffer, 0, 0, 0, 0) // close
		announce(c'Software framebuffer ready at /dev/fb0.\n')
	}
	// Sleep once before printing so the marker also proves the timer wakes PID 1.
	mut delay := Delay{ seconds: 1 }
	if C.vinit_syscall(101, i64(&delay), 0, 0, 0, 0) == 0 { // nanosleep
		announce(c'Vinix boot complete.\n')
	}
	delay = Delay{ seconds: 60 }
	for {
		C.vinit_syscall(101, i64(&delay), 0, 0, 0, 0)
	}
}
