// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// What the desktop draws with, which Settings' Graphics page chooses.
//
// There are three: gfx on the GPU, which is Vinix's own graphics API and
// machine code and nothing else; gfx through Mesa, which drives any GPU it has
// a driver for; and gfx on the CPU. Automatic takes the first of them that
// works. A GPU has to draw a test picture exactly right before it is given the
// screen (gfx/gpu.v), and one that fails later hands it back, so the worst a
// broken driver does is leave the CPU drawing.
//
// Mesa is a set of shared libraries, so the desktop that uses it is a second
// executable, vinix-desktop-mesa, built from the same source with
// `-d gfx_mesa`. The ordinary desktop, which is static and links none of it,
// becomes that one before it opens anything. Applications always run the
// ordinary one.
module main

import gfx
import loginchannel
import os

const desktop_mesa_path = '/usr/bin/vinix-desktop-mesa'
// Set for vinix-desktop-mesa, so that it never starts itself again.
const desktop_mesa_variable = 'VINIX_DESKTOP_MESA'
// While a GPU is being started, and until it has drawn this many frames, its
// name is in this file of the account's home. A start that finds a name there
// follows one that did not get that far with it, and does not try it again.
const renderer_attempt_name = '.vinix-renderer-starting'
const renderer_proven_scenes = 3

__global desktop_renderer = RendererState{}

struct RendererState {
mut:
	// What the preferences ask for, and what draws.
	choice Renderer
	active Renderer = .software
	// Why what was asked for is not what draws, for Settings and the log.
	problem string
	// It was asked for in Settings and will be followed by the next start.
	waiting bool
	// Scenes drawn since the GPU was started, until it has proven itself, and
	// which one that is. Automatic stands for none.
	scenes  int
	attempt Renderer
	// The screen has to be repainted whole.
	repaint bool
}

// renderer_candidates is what to try, best first. The CPU always works.
fn renderer_candidates(choice Renderer) [3]Renderer {
	return match choice {
		.automatic { [Renderer.gfx, .mesa, .software]! }
		.gfx { [Renderer.gfx, .software, .software]! }
		.mesa { [Renderer.mesa, .software, .software]! }
		.software { [Renderer.software, .software, .software]! }
	}
}

// desktop_has_mesa says whether this executable is the one with Mesa in it.
fn desktop_has_mesa() bool {
	$if gfx_mesa ? {
		return true
	}
	return false
}

fn desktop_mesa_installed() bool {
	return desktop_has_mesa() || os.is_executable(desktop_mesa_path)
}

fn renderer_attempt_path() string {
	return os.join_path_single(desktop_home, renderer_attempt_name)
}

// renderer_failed_attempts is what earlier starts were starting when they ended,
// one bit for each.
fn renderer_failed_attempts() u32 {
	path := renderer_attempt_path()
	defer { unsafe { path.free() } }
	if !os.is_file(path) {
		return 0
	}
	text := os.read_file(path) or { return 0 }
	defer { unsafe { text.free() } }
	mut failed := u32(0)
	for renderer in renderers {
		if text.contains(renderer.code() + '\n') {
			failed |= u32(1) << int(renderer)
		}
	}
	return failed
}

fn renderer_write_attempts(attempts u32) bool {
	path := renderer_attempt_path()
	defer { unsafe { path.free() } }
	if attempts == 0 {
		desktop_unlink(path)
		return true
	}
	mut file := os.create(path) or {
		unsafe { err.free() }
		return false
	}
	for renderer in renderers {
		if attempts & (u32(1) << int(renderer)) != 0 {
			file.write_string(renderer.code() + '\n') or {}
		}
	}
	// Best effort: a home in memory has nothing to sync.
	desktop_preferences_fsync(file.fd)
	file.close()
	return true
}

// renderer_begin_attempt says whether the attempt is on record.
fn renderer_begin_attempt(renderer Renderer) bool {
	desktop_renderer.attempt = renderer
	return renderer_write_attempts(renderer_failed_attempts() | u32(1) << int(renderer))
}

// renderer_end_attempt is for a start that ended, one way or the other.
fn renderer_end_attempt() {
	if desktop_renderer.attempt == .automatic {
		return
	}
	renderer_write_attempts(renderer_failed_attempts() & ~(u32(1) << int(desktop_renderer.attempt)))
	desktop_renderer.attempt = .automatic
}

// desktop_select_renderer opens the device the preferences ask for, or the
// next best. With `may_replace` it may become vinix-desktop-mesa instead, which
// is only right before anything else has been opened.
fn desktop_select_renderer(choice Renderer, may_replace bool) {
	desktop_renderer.choice = choice
	desktop_renderer.active = .software
	desktop_renderer.scenes = 0
	desktop_renderer.waiting = false
	desktop_renderer_set_problem('')
	if os.getenv('VINIX_GFX') != '' {
		// Asked for by whoever started this, for a test or a comparison.
		desktop_gfx_use(gfx.open())
		desktop_renderer.active = desktop_renderer_of(desktop_gfx_device.info)
		desktop_write_renderer_status()
		return
	}
	failed := renderer_failed_attempts()
	for candidate in renderer_candidates(choice) {
		if candidate == .software {
			break
		}
		if failed & (u32(1) << int(candidate)) != 0 {
			desktop_renderer_set_problem('${candidate.code()} did not survive its last start')
			continue
		}
		// The ordinary desktop has tried gfx before it became this one.
		if candidate == .gfx && choice == .automatic && may_replace && desktop_has_mesa() {
			continue
		}
		if candidate == .mesa && !desktop_has_mesa() {
			// A desktop that was just rebuilt here is the one to run, and there is
			// only the ordinary one of it.
			if !may_replace || os.getenv(desktop_mesa_variable) != ''
				|| desktop_is_development_session() || !os.is_executable(desktop_mesa_path) {
				if desktop_renderer.problem == '' {
					desktop_renderer_set_problem('the desktop with Mesa is not installed')
				}
			} else if !gfx.has_render_node() {
				desktop_renderer_set_problem('Mesa has no GPU to draw with')
			} else {
				desktop_exec_mesa()
				desktop_renderer_set_problem('vinix-desktop-mesa could not be started')
			}
			continue
		}
		// Without a record of it, a start that ends the program or the machine
		// would be made again and again. Only somebody who asked for it gets that.
		if !renderer_begin_attempt(candidate) && choice == .automatic {
			desktop_renderer_set_problem('the attempt cannot be recorded in ${desktop_home}')
			renderer_end_attempt()
			continue
		}
		device := gfx.open_backend(if candidate == .gfx { gfx.Backend.agx } else { gfx.Backend.mesa }) or {
			desktop_renderer_set_problem(err.msg())
			renderer_end_attempt()
			continue
		}
		mut opened := device
		if !opened.info.gpu_execution {
			desktop_renderer_set_problem('${opened.info.name} does not run gfx yet')
			opened.close()
			renderer_end_attempt()
			continue
		}
		desktop_gfx_use(opened)
		desktop_renderer.active = candidate
		desktop_write_renderer_status()
		return
	}
	// A machine without a GPU has nothing to explain.
	if choice == .automatic && !gfx.has_render_node() {
		desktop_renderer_set_problem('')
	}
	desktop_gfx_use(gfx.open_backend(.cpu) or { panic(err) })
	desktop_write_renderer_status()
}

fn desktop_renderer_of(info gfx.DeviceInfo) Renderer {
	if !info.gpu_execution {
		return .software
	}
	return if info.backend == .mesa { Renderer.mesa } else { Renderer.gfx }
}

fn desktop_renderer_set_problem(problem string) {
	unsafe { desktop_renderer.problem.free() }
	desktop_renderer.problem = problem.clone()
}

// What the desktop keeps in a device's memory says which device it was.
__global desktop_gfx_generation = 0

fn desktop_gfx_use(device &gfx.Device) {
	desktop_gfx_generation++
	desktop_gfx_device = unsafe { device }
	desktop_gfx_commands = desktop_gfx_device.new_command_buffer()
}

// desktop_gfx_open is for what draws without having chosen: an application's
// own pictures, a test.
fn desktop_gfx_open() {
	desktop_gfx_use(gfx.open_backend(.cpu) or { panic(err) })
}

// desktop_gfx_use_cpu leaves a GPU that cannot hold the screen.
fn desktop_gfx_use_cpu() {
	desktop_gfx_close()
	desktop_gfx_open()
	desktop_renderer.active = .software
	desktop_renderer_set_problem('no GPU memory for the screen')
	renderer_end_attempt()
	desktop_write_renderer_status()
}

fn desktop_gfx_close() {
	desktop_gfx_recording = false
	if desktop_gfx_commands != unsafe { nil } {
		desktop_gfx_commands.free()
		desktop_gfx_commands = unsafe { nil }
	}
	if desktop_gfx_device != unsafe { nil } {
		desktop_gfx_device.close()
		unsafe { free(desktop_gfx_device) }
		desktop_gfx_device = unsafe { nil }
	}
}

// desktop_exec_mesa becomes vinix-desktop-mesa. It returns only if it cannot.
fn desktop_exec_mesa() {
	// The session manager's channel is closed on exec unless it is handed on.
	if os.getenv('VINIX_SESSION_FD') != '' {
		loginchannel.prepare_replacement() or { return }
	}
	os.setenv(desktop_mesa_variable, '1', true)
	mut environment := []string{}
	for name, value in os.environ() {
		environment << name + '=' + value
	}
	os.execve(desktop_mesa_path, os.args[1..], environment) or { eprintln('vinix-desktop: ${err}') }
	os.unsetenv(desktop_mesa_variable)
}

// renderer_scene_drawn counts a GPU's first frames, and notices one that has
// failed.
fn renderer_scene_drawn() {
	if desktop_gfx_device.is_lost() {
		if desktop_renderer.active != .software {
			eprintln('vinix-desktop: ${desktop_gfx_device.info.name}: ${desktop_gfx_device.lost_reason()}; the CPU draws from here on')
			desktop_renderer.active = .software
			desktop_renderer_set_problem(desktop_gfx_device.lost_reason())
			desktop_renderer.repaint = true
			renderer_end_attempt()
			desktop_write_renderer_status()
		}
		return
	}
	if desktop_renderer.scenes < renderer_proven_scenes {
		desktop_renderer.scenes++
		if desktop_renderer.scenes == renderer_proven_scenes {
			renderer_end_attempt()
		}
	}
}

// apply_renderer follows a choice made in Settings: at once, except for Mesa in
// the desktop that is built without it, which the next start follows.
fn (mut d Desktop) apply_renderer() {
	if desktop_renderer.repaint {
		desktop_renderer.repaint = false
		d.dirty = true
	}
	if d.settings.renderer == desktop_renderer.choice {
		return
	}
	// Asking again is how somebody retries what did not survive its start.
	desktop_renderer.attempt = .automatic
	renderer_write_attempts(0)
	if d.settings.renderer == .mesa && !desktop_has_mesa() {
		desktop_renderer.choice = .mesa
		desktop_renderer.waiting = true
		desktop_write_renderer_status()
		return
	}
	d.canvas.release()
	d.free_wallpaper()
	d.invalidate_wallpaper()
	desktop_gfx_close()
	desktop_select_renderer(d.settings.renderer, false)
	d.canvas = new_screen_canvas(d.canvas.width, d.canvas.height, d.canvas.physical_width,
		d.canvas.physical_height, d.canvas.scale)
	d.cursor_backing.box = DamageRect{}
	d.dirty = true
	desktop_log_renderer()
}

fn desktop_log_renderer() {
	eprintln('vinix-desktop: drawing with ${desktop_renderer.active.code()} on ${desktop_gfx_name()}')
	if desktop_renderer.problem != '' {
		eprintln('vinix-desktop: ${desktop_renderer.problem}')
	}
}

// ── What Settings shows ────────────────────────────────────────────

// Settings is another process. What draws, and why, is in a file of the
// session's runtime directory, one thing per line: the renderer asked for, the
// one drawing, the device, whether Mesa's desktop is installed, whether the next
// start is to change anything, and what went wrong.
fn desktop_renderer_status_path() string {
	if desktop_identity.uid == 0 {
		return '/run/vinix-desktop-renderer'
	}
	text := desktop_identity.uid.str()
	defer { unsafe { text.free() } }
	return '/run/user/' + text + '/vinix-desktop-renderer'
}

fn desktop_write_renderer_status() {
	path := desktop_renderer_status_path()
	installed := if desktop_mesa_installed() { 'installed' } else { 'missing' }
	waiting := if desktop_renderer.waiting { 'waiting' } else { 'current' }
	status := '${desktop_renderer.choice.code()}\n${desktop_renderer.active.code()}\n${desktop_gfx_device.info.name}\n${installed}\n${waiting}\n${desktop_renderer.problem}\n'
	desktop_write_file(path, status.str, u64(status.len))
	unsafe {
		status.free()
		path.free()
	}
}

struct RendererStatus {
mut:
	known     bool
	choice    Renderer
	active    Renderer
	device    string
	installed bool
	waiting   bool
	problem   string
}

fn (mut s RendererStatus) free() {
	unsafe {
		s.device.free()
		s.problem.free()
	}
	s = RendererStatus{}
}

fn parse_renderer_status(text string) RendererStatus {
	lines := text.split_into_lines()
	defer { unsafe { lines.free() } }
	if lines.len < 5 {
		return RendererStatus{}
	}
	choice := renderer_from_code(lines[0]) or { return RendererStatus{} }
	active := renderer_from_code(lines[1]) or { return RendererStatus{} }
	return RendererStatus{
		known:     true
		choice:    choice
		active:    active
		device:    lines[2].clone()
		installed: lines[3] == 'installed'
		waiting:   lines[4] == 'waiting'
		problem:   if lines.len > 5 { lines[5].clone() } else { '' }
	}
}

fn read_renderer_status() RendererStatus {
	path := desktop_renderer_status_path()
	defer { unsafe { path.free() } }
	text := os.read_file(path) or { return RendererStatus{} }
	defer { unsafe { text.free() } }
	return parse_renderer_status(text)
}
