// SPDX-License-Identifier: GPL-2.0-or-later
// Staged in sokol.sapp for the Vinix build of Vendetta.
@[has_globals]
module sapp

import desktop.windowfb
import os
import sync
import time

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GL/gl.h>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>

// Sokol's portable code owns callback ordering and the public sapp state.
@[typedef]
struct C._sapp_t {
mut:
	valid              bool
	quit_requested     bool
	quit_ordered       bool
	fullscreen         bool
	present_on_demand  bool
	present_requested  bool
	framebuffer_width  i32
	framebuffer_height i32
	window_width       i32
	window_height      i32
}

type VinixDeadline = fn () f64
type VinixCleanup = fn ()

__global C._sapp C._sapp_t
__global C._sapp_vinix_deadline VinixDeadline
__global vinix_wake_fd = i32(-1)
__global vinix_wake_lock = sync.new_mutex()
__global vinix_window = &windowfb.Window(unsafe { nil })
__global vinix_shutdown VinixCleanup = unsafe { nil }

pub fn vinix_before_close(callback fn ()) {
	vinix_shutdown = callback
}

fn C._sapp_init_state(&Desc)
fn C._sapp_discard_state()
fn C._sapp_frame()
fn C._sapp_call_event(&Event) bool
fn C._sapp_call_cleanup()

fn C.pipe2(&i32, i32) i32
fn C.poll(voidptr, uint, i32) i32
fn C.eglGetPlatformDisplay(u32, voidptr, voidptr) voidptr
fn C.eglInitialize(voidptr, voidptr, voidptr) u32
fn C.eglTerminate(voidptr) u32
fn C.eglBindAPI(u32) u32
fn C.eglGetError() i32
fn C.eglChooseConfig(voidptr, &i32, &voidptr, i32, &i32) u32
fn C.eglCreateContext(voidptr, voidptr, voidptr, &i32) voidptr
fn C.eglDestroyContext(voidptr, voidptr) u32
fn C.eglCreatePbufferSurface(voidptr, voidptr, &i32) voidptr
fn C.eglDestroySurface(voidptr, voidptr) u32
fn C.eglMakeCurrent(voidptr, voidptr, voidptr, voidptr) u32
fn C.glBindFramebuffer(u32, u32)
fn C.glReadPixels(i32, i32, i32, i32, u32, u32, voidptr)
fn C.glGetError() u32

struct VinixGl {
	display voidptr
	config  voidptr
	context voidptr
mut:
	surface voidptr
}

fn vinix_egl() !VinixGl {
	// Use Mesa's surfaceless platform explicitly. There is no EGL window
	// system connection and the pbuffer survives until the next resize.
	display := C.eglGetPlatformDisplay(C.EGL_PLATFORM_SURFACELESS_MESA, unsafe { nil }, unsafe { nil })
	if display == unsafe { nil } || C.eglInitialize(display, unsafe { nil }, unsafe { nil }) == 0 {
		return error('surfaceless EGL initialization failed (${C.eglGetError():x})')
	}
	mut success := false
	defer { if !success { C.eglTerminate(display) } }
	attrs := [i32(C.EGL_SURFACE_TYPE), C.EGL_PBUFFER_BIT, C.EGL_RENDERABLE_TYPE, C.EGL_OPENGL_BIT,
		C.EGL_RED_SIZE, 8, C.EGL_GREEN_SIZE, 8, C.EGL_BLUE_SIZE, 8, C.EGL_ALPHA_SIZE, 8,
		C.EGL_DEPTH_SIZE, 24, C.EGL_STENCIL_SIZE, 8, C.EGL_NONE]!
	mut config := voidptr(unsafe { nil })
	mut count := i32(0)
	if C.eglBindAPI(C.EGL_OPENGL_API) == 0 || C.eglChooseConfig(display, &attrs[0], &config, 1, &count) == 0 || count == 0 {
		return error('no EGL OpenGL pbuffer configuration')
	}
	version := [i32(C.EGL_CONTEXT_MAJOR_VERSION), 3, C.EGL_CONTEXT_MINOR_VERSION, 3,
		C.EGL_CONTEXT_OPENGL_PROFILE_MASK, C.EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT, C.EGL_NONE]!
	context := C.eglCreateContext(display, config, unsafe { nil }, &version[0])
	if context == unsafe { nil } {
		return error('cannot create OpenGL 3.3 core context (${C.eglGetError():x})')
	}
	success = true
	return VinixGl{ display: display, config: config, context: context }
}

fn (mut gl VinixGl) resize(width int, height int) ! {
	attrs := [i32(C.EGL_WIDTH), i32(width), C.EGL_HEIGHT, i32(height), C.EGL_NONE]!
	surface := C.eglCreatePbufferSurface(gl.display, gl.config, &attrs[0])
	if surface == unsafe { nil } {
		return error('cannot allocate EGL pbuffer (${C.eglGetError():x})')
	}
	if C.eglMakeCurrent(gl.display, surface, surface, gl.context) == 0 {
		C.eglDestroySurface(gl.display, surface)
		return error('cannot bind EGL pbuffer (${C.eglGetError():x})')
	}
	if gl.surface != unsafe { nil } { C.eglDestroySurface(gl.display, gl.surface) }
	gl.surface = surface
}

fn (gl &VinixGl) close() {
	C.eglMakeCurrent(gl.display, unsafe { nil }, unsafe { nil }, unsafe { nil })
	if gl.surface != unsafe { nil } { C.eglDestroySurface(gl.display, gl.surface) }
	C.eglDestroyContext(gl.display, gl.context)
	C.eglTerminate(gl.display)
}

fn vinix_present(mut window windowfb.Window, mut pixels []u32) ! {
	width, height := window.surface.width, window.surface.height
	if pixels.len != width * height { pixels = []u32{len: width * height} }
	C.glBindFramebuffer(C.GL_READ_FRAMEBUFFER, 0)
	C.glReadPixels(0, 0, i32(width), i32(height), C.GL_BGRA, C.GL_UNSIGNED_BYTE, pixels.data)
	if C.glGetError() != C.GL_NO_ERROR { return error('OpenGL readback failed') }
	stride := width * int(sizeof(u32))
	for row in 0 .. height {
		unsafe { C.memcpy(window.surface.back + row * width, &pixels[(height - row - 1) * width], uint(stride)) }
	}
	window.present()!
}

fn vinix_draw(mut window windowfb.Window, mut pixels []u32) ! {
	C._sapp.present_requested = false
	C._sapp_frame()
	if !C._sapp.present_on_demand || C._sapp.present_requested {
		vinix_present(mut window, mut pixels)!
	}
}

struct VinixPollFd {
mut:
	fd      i32
	events  i16
	revents i16
}

fn vinix_poll(mut window windowfb.Window, wake i32, timeout i32) !bool {
	mut descriptors := [VinixPollFd{
		fd:     i32(window.event_fd())
		events: i16(C.POLLIN | if window.connection.wants_write() { C.POLLOUT } else { 0 })
	}, VinixPollFd{ fd: wake, events: C.POLLIN }]!
	ready := C.poll(voidptr(&descriptors[0]), descriptors.len, timeout)
	if ready < 0 {
		if C.errno == C.EINTR { return false }
		return error('Vinix window poll failed')
	}
	if descriptors[0].revents & C.POLLOUT != 0 { window.connection.flush()! }
	if descriptors[1].revents & C.POLLIN != 0 {
		mut signals := [256]u8{}
		// Read one batch so a busy producer cannot starve window input.
		C.read(wake, &signals[0], signals.len)
		return true
	}
	return ready == 0
}

@[export: 'vinix_sapp_wake']
fn vinix_sapp_wake() {
	vinix_wake_lock.lock()
	if vinix_wake_fd >= 0 { C.write(vinix_wake_fd, c'1', 1) }
	vinix_wake_lock.unlock()
}

@[export: 'vinix_sapp_title']
fn vinix_sapp_title(title &char) {
	if vinix_window != unsafe { nil } {
		unsafe { vinix_window.set_title(title.vstring()) or {} }
	}
}

@[export: 'vinix_sapp_maximize']
fn vinix_sapp_maximize(enabled bool) {
	if vinix_window != unsafe { nil } { vinix_window.set_maximized(enabled) or {} }
}

fn vinix_dimensions(width int, height int) {
	C._sapp.window_width = i32(width)
	C._sapp.window_height = i32(height)
	C._sapp.framebuffer_width = i32(width)
	C._sapp.framebuffer_height = i32(height)
}

@[export: 'vinix_sapp_run']
fn vinix_sapp_run(desc &Desc) {
	vinix_loop(desc) or {
		eprintln('vendetta: ${err}')
		exit(1)
	}
}

fn vinix_loop(desc &Desc) ! {
	C._sapp_init_state(desc)
	defer { C._sapp_discard_state() }
	path := windowfb.socket_path()
	title := unsafe { desc.window_title.vstring() }
	mut window := windowfb.open_at(path, title, desc.width, desc.height) or {
		windowfb.open_at_with_features(path, title, desc.width, desc.height, windowfb.resize_buffers)!
	}
	defer { window.close() }
	vinix_window = &window
	defer { vinix_window = unsafe { nil } }
	mut gl := vinix_egl()!
	defer { gl.close() }
	gl.resize(window.surface.width, window.surface.height)!
	vinix_dimensions(window.surface.width, window.surface.height)
	C._sapp.valid = true
	defer {
		if vinix_shutdown != unsafe { nil } { vinix_shutdown() }
		C._sapp_call_cleanup()
	}
	mut wake := [2]i32{}
	if C.pipe2(&wake[0], C.O_CLOEXEC | C.O_NONBLOCK) != 0 {
		return error('cannot create window wake pipe')
	}
	vinix_wake_lock.lock()
	vinix_wake_fd = wake[1]
	vinix_wake_lock.unlock()
	defer {
		vinix_wake_lock.lock()
		vinix_wake_fd = -1
		C.close(wake[1])
		C.close(wake[0])
		vinix_wake_lock.unlock()
	}
	mut input := VinixInput{}
	mut message := windowfb.Message{}
	mut pixels := []u32{}
	// The compositor can already have queued focus and resize events. Sokol
	// runs the app's init callback on its first frame, before it can handle them.
	vinix_draw(mut window, mut pixels)!
	mut next_frame := time.ticks() + 16
	mut needs_frame := false
	for {
		if C._sapp.quit_ordered { break }
		for {
			if !window.receive(unsafe { &message })! { break }
			if message.kind == .close {
				C._sapp.quit_requested = true
				break
			}
			if message.kind == .configure && message.length != 0 {
				gl.resize(window.surface.width, window.surface.height)!
				vinix_dimensions(window.surface.width, window.surface.height)
			}
			input.event(&message)
			if message.kind != .frame_done { needs_frame = true }
		}
		if C._sapp.quit_requested {
			input.emit(.quit_requested, .invalid, 0, false, .invalid, 0, 0)
			if C._sapp.quit_requested { break }
		}
		now := time.ticks()
		if !window.frame_pending && (needs_frame || !C._sapp.present_on_demand) && now >= next_frame {
			needs_frame = false
			vinix_draw(mut window, mut pixels)!
			next_frame = now + 16
		}
		mut timeout := i32(-1)
		if !window.frame_pending {
			if needs_frame || !C._sapp.present_on_demand {
				remaining := next_frame - time.ticks()
				timeout = if remaining > 0 { i32(remaining) } else { 0 }
			} else if C._sapp_vinix_deadline != unsafe { nil } {
				seconds := C._sapp_vinix_deadline()
				if seconds >= 0 { timeout = i32(seconds * 1000 + 0.999) }
			}
		}
		if !C._sapp.quit_requested && !C._sapp.quit_ordered {
			woke := vinix_poll(mut window, wake[0], timeout)!
			needs_frame = needs_frame || woke
		}
	}
}
