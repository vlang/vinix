// SPDX-License-Identifier: GPL-2.0-or-later
// Isolated Xlib client for the native hosted diagnostics fixture.
module main

import os
import time

#include <X11/Xlib.h>

@[typedef]
struct C.Display {}

@[typedef]
struct C.XClientData {
mut:
	l [5]i64
}

@[typedef]
struct C.XClientMessageEvent {
mut:
	window       u64
	message_type u64
	format       int
	data         C.XClientData
}

@[typedef]
struct C.XEvent {
mut:
	@type   int
	xclient C.XClientMessageEvent
}

fn C.XOpenDisplay(voidptr) &C.Display
fn C.XDefaultRootWindow(voidptr) u64
fn C.XCreateSimpleWindow(voidptr, u64, int, int, u32, u32, u32, u64, u64) u64
fn C.XInternAtom(voidptr, &char, int) u64
fn C.XSetWMProtocols(voidptr, u64, &u64, int) int
fn C.XMapWindow(voidptr, u64) int
fn C.XDestroyWindow(voidptr, u64) int
fn C.XPending(voidptr) int
fn C.XNextEvent(voidptr, &C.XEvent) int
fn C.XSendEvent(voidptr, u64, int, i64, &C.XEvent) int
fn C.XFlush(voidptr) int

const mode_path = '/home/x11-fixture/client-ping-mode'
const status_path = '/home/x11-fixture/client-ping-status'

fn echo(display &C.Display, root u64, mut event C.XEvent) ! {
	event.xclient.window = root
	if C.XSendEvent(display, root, 0, C.SubstructureNotifyMask | C.SubstructureRedirectMask,
		&event) == 0 {
		return error('could not echo EWMH ping')
	}
	C.XFlush(display)
}

fn run() ! {
	if os.getenv('VINIX_X11_CLIENT_PING') != '' || os.getenv('VINIX_X11_HEALTH_FD') != '' {
		return error('bridge channel leaked to client')
	}
	display := C.XOpenDisplay(unsafe { nil })
	if isnil(display) { return error('could not open authenticated X display') }
	root := C.XDefaultRootWindow(display)
	mut window := C.XCreateSimpleWindow(display, root, 0, 0, 200, 100, 0, 0, 0x467abc)
	protocols := C.XInternAtom(display, c'WM_PROTOCOLS', 0)
	ping := C.XInternAtom(display, c'_NET_WM_PING', 0)
	if C.XSetWMProtocols(display, window, &ping, 1) == 0 {
		return error('could not advertise EWMH ping')
	}
	C.XMapWindow(display, window)
	C.XFlush(display)
	mut sequence := 0
	mut pending := C.XEvent{}
	mut dropped := false
	for {
		mode := os.read_file(mode_path)!
		defer { unsafe { mode.free() } }
		if dropped && mode == 'late' {
			echo(display, root, mut pending)!
			dropped = false
			os.write_file(status_path, '${sequence} late')!
		}
		for C.XPending(display) > 0 {
			mut event := C.XEvent{}
			C.XNextEvent(display, &event)
			if event.@type != C.ClientMessage || event.xclient.message_type != protocols
				|| event.xclient.format != 32 || u64(event.xclient.data.l[0]) != ping {
				continue
			}
			if event.xclient.window != window || event.xclient.data.l[1] == 0
				|| u32(event.xclient.data.l[2]) != u32(window) || event.xclient.data.l[3] != 0
				|| event.xclient.data.l[4] != 0 {
				return error('invalid probe received')
			}
			sequence++
			match mode {
				'drop' {
					pending = event
					dropped = true
					// Stale timestamps must not clear the real deadline.
					event.xclient.data.l[1]++
					echo(display, root, mut event)!
					os.write_file(status_path, '${sequence} drop')!
				}
				'replace' {
					if sequence != 5 { return error('client probed after replacement by unsupported window') }
					C.XDestroyWindow(display, window)
					window = C.XCreateSimpleWindow(display, root, 0, 0, 200, 100, 0, 0, 0x123456)
					C.XMapWindow(display, window)
					C.XFlush(display)
					os.write_file(status_path, '${sequence} replaced')!
				}
				else {
					echo(display, root, mut event)!
					os.write_file(status_path, '${sequence} echo')!
				}
			}
		}
		time.sleep(20 * time.millisecond)
	}
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
