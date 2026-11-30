// SPDX-License-Identifier: GPL-2.0-or-later
// gpucheck draws random pictures on a GPU and on the CPU and compares every
// pixel, then times both on frames the size of a screen. It needs a machine
// whose GPU executes: an M1 for `agx`, anything Mesa drives for `mesa` (and
// then a build with -d gfx_mesa).
//
//	gpucheck agx|mesa [ROUNDS]
//
// As PID 1 it powers the machine off when it is done. The last line is
// GFX GPU CHECK: PASS or FAIL.
module main

import gfx
import os
import time

#include <sys/reboot.h>
#include <unistd.h>

fn C.reboot(command i32) i32
fn C.sync()
fn C.getpid() i32

struct Random {
mut:
	state u64 = 88172645463325252
}

fn (mut g Random) below(limit int) int {
	g.state ^= g.state << 13
	g.state ^= g.state >> 7
	g.state ^= g.state << 17
	return int((g.state >> 11) % u64(limit))
}

fn fill_randomly(mut g Random, t &gfx.Texture) {
	for y in 0 .. t.height {
		for x in 0 .. t.width {
			unsafe {
				if t.format == .a8 {
					(&u8(t.row(y)))[x] = u8(if g.below(3) == 0 { 0 } else { g.below(256) })
				} else {
					(&u32(t.row(y)))[x] = u32(g.below(1 << 24)) | u32(g.below(256)) << 24
				}
			}
		}
	}
}

fn same_start(a &gfx.Texture, b &gfx.Texture) {
	for y in 0 .. a.height {
		unsafe { vmemcpy(b.row(y), a.row(y), a.width * a.format.bytes_per_element()) }
	}
}

// Sources every device can read: some the GPU's own, some ordinary memory,
// which is staged.
struct Sources {
mut:
	image  &gfx.Texture = unsafe { nil }
	swaped &gfx.Texture = unsafe { nil }
	mask   &gfx.Texture = unsafe { nil }
}

fn draw(mut g Random, mut cb gfx.CommandBuffer, dst &gfx.Texture, s &Sources, count int) {
	for _ in 0 .. count {
		x := g.below(dst.width + 60) - 30
		y := g.below(dst.height + 60) - 30
		w := 1 + g.below(dst.width)
		h := 1 + g.below(dst.height)
		color := u32(g.below(1 << 24))
		image := if g.below(2) == 0 { s.image } else { s.swaped }
		sx := g.below(image.width)
		sy := g.below(image.height)
		from := gfx.Rect{sx, sy, 1 + g.below(image.width - sx), 1 + g.below(image.height - sy)}
		match g.below(9) {
			0 { cb.fill(dst, gfx.Rect{x, y, w, h}, color) }
			1, 2 { cb.blend_fill(dst, gfx.Rect{x, y, w, h}, color, u32(g.below(256))) }
			3 { cb.copy(image, from, dst, x, y) }
			4 { cb.copy_opaque(image, from, dst, x, y) }
			5 { cb.mask(s.mask, s.mask.bounds(), dst, x, y, color, u32(1 + g.below(255))) }
			6 { cb.scale(image, from, dst, gfx.Rect{x, y, w, h}, .nearest) }
			7 { cb.scale(image, from, dst, gfx.Rect{x, y, w, h}, .bilinear) }
			else { cb.image(image, from, dst, x, y) }
		}
	}
}

fn check(backend gfx.Backend, rounds int) !bool {
	mut gpu := gfx.open_backend(backend)!
	println('gfx-gpu: ${gpu.info.name}, GPU execution ${gpu.info.gpu_execution}')
	if !gpu.info.gpu_execution {
		return error('this device does not execute on a GPU')
	}
	mut cpu := gfx.open_backend(.cpu)!
	mut g := Random{}
	mut good := true
	mut on_gpu := gpu.new_command_buffer()
	mut on_cpu := cpu.new_command_buffer()
	for round in 0 .. rounds {
		width := 300 + g.below(700)
		height := 200 + g.below(500)
		format := if round % 3 == 2 { gfx.Format.xbgr8888 } else { gfx.Format.xrgb8888 }
		mut got := gpu.new_texture(width, height, format)!
		mut expected := cpu.new_texture(width, height, format)!
		fill_randomly(mut g, expected)
		same_start(expected, got)
		// Half the rounds read textures of the GPU, the others program memory.
		mut owner := if round % 2 == 0 { gpu } else { cpu }
		mut sources := Sources{
			image:  owner.new_texture(130, 170, .xrgb8888)!
			swaped: owner.new_texture(90, 70, .xbgr8888)!
			mask:   owner.new_texture(120, 60, .a8)!
		}
		fill_randomly(mut g, sources.image)
		fill_randomly(mut g, sources.swaped)
		fill_randomly(mut g, sources.mask)
		seed := g.state
		draw(mut g, mut on_cpu, expected, sources, 60)
		g.state = seed
		draw(mut g, mut on_gpu, got, sources, 60)
		on_cpu.commit()!
		on_gpu.commit()!
		for y in 0 .. height {
			if unsafe { vmemcmp(got.row(y), expected.row(y), width * 4) } != 0 {
				println('gfx-gpu: FAIL round ${round} (${width}x${height}): row ${y} differs')
				good = false
				break
			}
		}
		owner.free_texture(mut sources.image)
		owner.free_texture(mut sources.swaped)
		owner.free_texture(mut sources.mask)
		gpu.free_texture(mut got)
		cpu.free_texture(mut expected)
	}
	if gpu.is_lost() {
		return error('the GPU was lost: ${gpu.lost_reason()}')
	}
	statistics := gpu.statistics()
	println('gfx-gpu: ${rounds} pictures compared, ${statistics.gpu_batches} batches on the GPU, ${statistics.cpu_batches} on the CPU')
	if statistics.gpu_batches == 0 {
		return error('nothing ran on the GPU')
	}
	measure(mut gpu, mut on_gpu, 'GPU')!
	measure(mut cpu, mut on_cpu, 'CPU')!
	if gpu.is_lost() {
		return error('the GPU was lost: ${gpu.lost_reason()}')
	}
	on_gpu.free()
	on_cpu.free()
	gpu.close()
	return good
}

fn measure(mut device gfx.Device, mut cb gfx.CommandBuffer, name string) ! {
	width, height := 2560, 1600
	mut frame := device.new_texture(width, height, .xrgb8888)!
	mut window := device.new_texture(1280, 800, .xrgb8888)!
	for label in ['fill', 'blend', 'copy', 'scale 2x', 'bilinear', 'desktop'] {
		started := time.sys_mono_now()
		for _ in 0 .. 10 {
			match label {
				'fill' {
					cb.fill(frame, frame.bounds(), 0x336699)
				}
				'blend' {
					cb.blend_fill(frame, frame.bounds(), 0x336699, 100)
				}
				'copy' {
					cb.copy(window, window.bounds(), frame, 100, 100)
				}
				'scale 2x' {
					cb.scale(window, window.bounds(), frame, frame.bounds(), .nearest)
				}
				'bilinear' {
					cb.scale(window, window.bounds(), frame, gfx.Rect{0, 0, 2300, 1500}, .bilinear)
				}
				else {
					cb.scale(window, window.bounds(), frame, frame.bounds(), .nearest)
					for i in 0 .. 6 {
						cb.blend_fill(frame, gfx.Rect{100 + 200 * i, 80 + 60 * i, 1300, 900}, 0, 40)
						cb.fill(frame, gfx.Rect{110 + 200 * i, 90 + 60 * i, 1280, 880}, 0xf0f0f0)
						cb.copy(window, window.bounds(), frame, 120 + 200 * i, 130 + 60 * i)
					}
				}
			}

			cb.commit()!.wait()
		}
		elapsed := time.sys_mono_now() - started
		println('gfx-gpu: ${name} ${label}: ${f64(elapsed) / 10e6:.2f} ms')
	}
	device.free_texture(mut frame)
	device.free_texture(mut window)
}

fn main() {
	mut backend := gfx.Backend.agx
	$if gfx_mesa ? {
		backend = .mesa
		// As PID 1 this is a test of Mesa itself (gfx/tools/mesa_vm.v), in a
		// machine without a GPU.
		if C.getpid() == 1 {
			os.setenv('VINIX_GFX_SOFTWARE_GL', '1', true)
		}
	}
	if os.args.len > 1 {
		backend = if os.args[1] == 'mesa' { gfx.Backend.mesa } else { gfx.Backend.agx }
	}
	rounds := if os.args.len > 2 { os.args[2].int() } else { 30 }
	good := check(backend, rounds) or {
		println('gfx-gpu: FAIL ${err.msg()}')
		false
	}
	println(if good { 'GFX GPU CHECK: PASS' } else { 'GFX GPU CHECK: FAIL' })
	if C.getpid() == 1 {
		C.sync()
		C.reboot(i32(0x4321fedc))
	}
	exit(if good { 0 } else { 1 })
}
