// SPDX-License-Identifier: GPL-2.0-or-later
// gl-show-frame WIDTH HEIGHT TITLE shows one picture in an ordinary desktop window until
// the window is closed. It reads the picture from its input: four bytes a pixel, red first,
// the bottom row first, as glReadPixels returns RGBA.
//
// It is for programs that render off screen, such as gl-triangle-agx: what they write to
// /dev/fb0 themselves the desktop paints over. It exits with 0 as soon as the desktop has
// the picture, leaving a process behind that owns the window, and with 1 if there is no
// desktop, so that the caller can show the picture some other way.
module main

import desktop.windowfb
import os

#include <fcntl.h>
#include <signal.h>
#include <unistd.h>

fn C.fork() i32
fn C.setsid() i32
fn C._exit(i32)
fn C.dup2(i32, i32) i32

const background = u32(0x101418)
const first_frame_ms = 3000

struct Picture {
	pixels &u8
	width  int
	height int
}

// read_exactly fills `buffer` from the standard input.
fn read_exactly(mut buffer []u8) bool {
	mut done := 0
	for done < buffer.len {
		n := unsafe { C.read(0, &buffer[done], uint(buffer.len - done)) }
		if n < 0 && C.errno == C.EINTR {
			continue
		}
		if n <= 0 {
			return false
		}
		done += int(n)
	}
	return true
}

// color returns the pixel at (x, y) of the picture, from its top left, as XRGB.
fn (p &Picture) color(x int, y int) u32 {
	return unsafe {
		at := p.pixels + (uint(p.height - 1 - y) * uint(p.width) + uint(x)) * 4
		u32(at[0]) << 16 | u32(at[1]) << 8 | u32(at[2])
	}
}

// fitted returns the largest size of the picture's shape inside `width` by `height`.
fn (p &Picture) fitted(width int, height int) (int, int) {
	if i64(width) * p.height <= i64(height) * p.width {
		return width, int_max(int(i64(width) * p.height / p.width), 1)
	}
	return int_max(int(i64(height) * p.width / p.height), 1), height
}

// paint draws the picture in the middle of the window, as large as it fits.
fn (p &Picture) paint(mut window windowfb.Window) {
	surface := window.surface
	width, height := p.fitted(surface.width, surface.height)
	left, top := (surface.width - width) / 2, (surface.height - height) / 2
	for y in 0 .. surface.height {
		row := unsafe { surface.back + uint(y) * uint(surface.width) }
		inside := y >= top && y < top + height
		for x in 0 .. surface.width {
			unsafe {
				row[x] = if inside && x >= left && x < left + width {
					p.color(int(i64(x - left) * p.width / width), int(i64(y - top) * p.height / height))
				} else {
					background
				}
			}
		}
	}
}

// show presents the picture and waits until the desktop has copied it.
fn (p &Picture) show(mut window windowfb.Window) !bool {
	p.paint(mut window)
	window.present()!
	mut event := windowfb.Message{}
	for window.frame_pending {
		if !window.connection.wait(first_frame_ms)! {
			return error('the desktop did not take the picture')
		}
		for window.receive(unsafe { &event })! {
			if event.kind == .close {
				return false
			}
		}
	}
	return true
}

// keep serves the window until it is closed.
fn (p &Picture) keep(mut window windowfb.Window) {
	mut event := windowfb.Message{}
	// The size may have changed while the first frame was waited for.
	mut dirty := true
	for {
		if dirty && !window.frame_pending {
			p.paint(mut window)
			window.present() or { return }
			dirty = false
		}
		window.connection.wait(-1) or { return }
		for window.receive(unsafe { &event }) or { return } {
			match event.kind {
				.close { return }
				.configure { dirty = true }
				else {}
			}
		}
	}
}

fn fail(message string) {
	eprintln('gl-show-frame: ${message}')
	exit(1)
}

fn main() {
	if os.args.len != 4 {
		eprintln('usage: gl-show-frame WIDTH HEIGHT TITLE < RGBA')
		exit(2)
	}
	width, height := os.args[1].int(), os.args[2].int()
	windowfb.surface_size(width, height) or { fail(err.msg()) }
	// Not the caller's GPU or other descriptors: the window outlives the caller.
	for fd in 3 .. 256 {
		C.close(fd)
	}
	mut pixels := []u8{len: width * height * 4}
	if !read_exactly(mut pixels) {
		fail('the picture is shorter than ${width} by ${height} pixels')
	}
	picture := Picture{
		pixels: unsafe { &pixels[0] }
		width:  width
		height: height
	}
	mut window := windowfb.open(os.args[3], width, height) or {
		fail(err.msg())
		return
	}
	open := picture.show(mut window) or {
		fail(err.msg())
		return
	}
	if !open {
		return
	}
	// The caller may be a command substitution that waits for every writer of its pipe,
	// and the terminal it runs in may be closed before the window is.
	pid := C.fork()
	if pid < 0 {
		fail('cannot leave a process behind for the window')
	}
	if pid > 0 {
		C._exit(0)
	}
	C.setsid()
	null := C.open(c'/dev/null', C.O_RDWR)
	if null >= 0 {
		for fd in 0 .. 3 {
			C.dup2(i32(null), i32(fd))
		}
	}
	picture.keep(mut window)
}
