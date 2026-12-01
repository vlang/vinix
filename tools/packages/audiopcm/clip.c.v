// SPDX-License-Identifier: GPL-2.0-or-later
module audiopcm

import time

pub const frame_bytes = channels * 2
pub const clip_limit = 2 * sample_rate * frame_bytes

$if linux {
	#define vinix_pcm_clip_sigaction sigaction
	#define vinix_pcm_clip_sigset sigset_t
	#define vinix_pcm_sigemptyset sigemptyset
	#define vinix_pcm_sigaddset sigaddset
	#define vinix_pcm_sigprocmask sigprocmask
	#define vinix_pcm_install_handler sigaction
	@[typedef]
	struct C.vinix_pcm_clip_sigset {}
	struct C.vinix_pcm_clip_sigaction {
	mut:
		sa_handler fn (int)
		sa_mask C.vinix_pcm_clip_sigset
		sa_flags int
	}
	fn C.vinix_pcm_sigemptyset(&C.vinix_pcm_clip_sigset) int
	fn C.vinix_pcm_sigaddset(&C.vinix_pcm_clip_sigset, int) int
	fn C.vinix_pcm_sigprocmask(int, &C.vinix_pcm_clip_sigset, voidptr) int
	fn C.vinix_pcm_install_handler(int, &C.vinix_pcm_clip_sigaction, voidptr) int
}

fn interrupt_clip(_signal int) {}

// This is called in a forked child of the graphical session. Closing the
// guard cancels playback. SIGUSR1 wakes an interruptible driver operation so
// the child can observe the closed guard before halting and closing the DSP.
pub fn play_clip(guard int, pcm []u8) bool {
	$if linux {
		return play_clip_linux(guard, pcm)
	} $else {
		return false
	}
}

$if linux {
	fn play_clip_linux(guard int, pcm []u8) bool {
		if guard < 0 || C.geteuid() == 0 || pcm.len == 0 || pcm.len > clip_limit
			|| pcm.len % frame_bytes != 0 {
			return false
		}
		mut handler := C.vinix_pcm_clip_sigaction{ sa_handler: interrupt_clip }
		mut unblocked := C.vinix_pcm_clip_sigset{}
		if C.vinix_pcm_sigemptyset(&handler.sa_mask) != 0 || C.vinix_pcm_sigemptyset(&unblocked) != 0
			|| C.vinix_pcm_sigaddset(&unblocked, C.SIGUSR1) != 0
			|| C.vinix_pcm_install_handler(C.SIGUSR1, &handler, unsafe { nil }) != 0
			|| C.vinix_pcm_sigprocmask(C.SIG_UNBLOCK, &unblocked, unsafe { nil }) != 0 {
			return false
		}
		if (guard > 0 && C.syscall(i64(C.SYS_close_range), u32(0), u32(guard - 1), u32(0)) != 0)
			|| C.syscall(i64(C.SYS_close_range), u32(guard + 1), u32(-1), u32(0)) != 0 {
			return false
		}
		unveil := $if arm64 { i64(249) } $else { i64(502) }
		pledge := $if arm64 { i64(248) } $else { i64(501) }
		if C.syscall(unveil, c'/dev/dsp', c'w') != 0
			|| C.syscall(unveil, voidptr(0), voidptr(0)) != 0
			|| C.syscall(pledge, c'stdio wpath audio', voidptr(0)) != 0 {
			return false
		}
		return play_clip_output(guard, pcm)
	}
}

fn clip_lease_alive(guard int, timeout int) bool {
	lease_alive(guard, timeout) or {
		unsafe { err.free() }
		return false
	}
	return true
}

fn play_clip_output(guard int, pcm []u8) bool {
	if !clip_lease_alive(guard, 0) { return false }
	dsp := output() or {
		unsafe { err.free() }
		return false
	}
	defer {
		// Closing a Vinix OSS owner drains queued output. Halt first so a
		// canceled or failed clip discards any audio still in the driver.
		C.ioctl(dsp, u64(0x5000), unsafe { nil })
		C.close(dsp)
	}
	mut written := 0
	deadline := time.sys_mono_now() + io_timeout_ns
	for written < pcm.len {
		if remaining_ms(deadline) == 0 || !clip_lease_alive(guard, 0) { return false }
		length := if pcm.len - written < chunk_limit { pcm.len - written } else { chunk_limit }
		n := C.write(dsp, unsafe { &u8(pcm.data) + written }, uint(length))
		if n < 0 && C.errno == C.EINTR { continue }
		if n < 0 && C.errno == C.EAGAIN {
			if !clip_lease_alive(guard, 5) { return false }
			continue
		}
		if n <= 0 || n % frame_bytes != 0 { return false }
		written += n
	}
	// The HDA DMA ring can drain before the codec has emitted its last frames.
	// A short tail wait keeps that output alive and still observes cancellation.
	return clip_lease_alive(guard, 0) && C.ioctl(dsp, u64(0x5001), unsafe { nil }) == 0
		&& clip_lease_alive(guard, 40)
}
