// SPDX-License-Identifier: GPL-2.0-or-later
// agxcheck exercises gfx's Apple GPU backend on a running Vinix: it opens
// the Asahi render node, names the GPU, allocates textures as GPU buffer
// objects, draws into them and compares every pixel with the CPU backend,
// then frees them and allocates again to see the address space reused.
//
// It runs on an M1 as an ordinary program and in QEMU as PID 1 against the
// kernel's fake G17 driver (gfx/tools/agx_vm.v). As PID 1 it powers the
// machine off when it is done. The last line is GFX AGX CHECK: PASS or FAIL.
module main

import gfx

#include <sys/reboot.h>
#include <unistd.h>

fn C.reboot(command i32) i32
fn C.sync()
fn C.getpid() i32

struct Check {
mut:
	failures int
}

fn (mut c Check) expect(ok bool, what string) {
	if ok {
		println('gfx-agx: ok ${what}')
	} else {
		println('gfx-agx: FAIL ${what}')
		c.failures++
	}
}

// draw records the same scene into any device's texture.
fn draw(mut cb gfx.CommandBuffer, target &gfx.Texture, glyphs &gfx.Texture, image &gfx.Texture) ! {
	cb.fill(target, target.bounds(), 0x203040)
	cb.blend_fill(target, gfx.Rect{8, 8, 100, 60}, 0xffcc00, 140)
	cb.copy(image, image.bounds(), target, 40, 30)
	cb.scale(image, image.bounds(), target, gfx.Rect{150, 20, 64, 48}, .bilinear)
	cb.scale_opaque(image, image.bounds(), target, gfx.Rect{150, 80, 64, 64}, .nearest)
	cb.mask(glyphs, glyphs.bounds(), target, 12, 120, 0xffffff, 255)
	cb.copy(target, gfx.Rect{0, 0, 64, 64}, target, 20, 20)
	cb.commit()!
}

fn fill_sources(image &gfx.Texture, glyphs &gfx.Texture) {
	for y in 0 .. image.height {
		for x in 0 .. image.width {
			unsafe {
				(&u32(image.row(y)))[x] = u32(x * 2654435761 + y * 40503) | 0xff000000
			}
		}
	}
	for y in 0 .. glyphs.height {
		for x in 0 .. glyphs.width {
			unsafe {
				(&u8(glyphs.row(y)))[x] = u8(if (x + y) % 5 == 0 {
					0
				} else {
					(x * 37 + y * 11) & 0xff
				})
			}
		}
	}
}

fn same(a &gfx.Texture, b &gfx.Texture) bool {
	for y in 0 .. a.height {
		for x in 0 .. a.width {
			if unsafe { (&u32(a.row(y)))[x] != (&u32(b.row(y)))[x] } {
				println('gfx-agx: first difference at ${x},${y}')
				return false
			}
		}
	}
	return true
}

fn run(mut check Check) ! {
	mut agx := gfx.open_backend(.agx)!
	info := agx.info
	println('gfx-agx: device ${info.name}, generation ${info.generation}, ${info.cores} cores, GPU execution ${info.gpu_execution}')
	check.expect(info.backend == .agx && info.generation >= 13 && info.unified_memory, 'device identity')

	// Where the GPU does not draw, the kernel's submission path still answers.
	if !info.gpu_execution {
		mut failed := ''
		agx.probe_submission() or { failed = err.msg() }
		check.expect(failed == '', 'batches go through the kernel and complete ${failed}')
	}
	mut cpu := gfx.open_backend(.cpu)!
	w, h := 320, 200
	mut target := agx.new_texture(w, h, .xrgb8888)!
	mut glyphs := agx.new_texture(90, 30, .a8)!
	mut image := agx.new_texture(48, 36, .xrgb8888)!
	page := u64(0x4000)
	check.expect(target.storage == .gpu && glyphs.storage == .gpu && image.storage == .gpu,
		'textures are GPU buffer objects')
	check.expect(target.gpu_address != 0 && target.gpu_address % page == 0
		&& glyphs.gpu_address % page == 0 && image.gpu_address % page == 0,
		'GPU addresses are page aligned')
	check.expect(target.gpu_address != glyphs.gpu_address && glyphs.gpu_address != image.gpu_address,
		'GPU addresses are distinct')
	println('gfx-agx: GPU addresses 0x${target.gpu_address:x} 0x${glyphs.gpu_address:x} 0x${image.gpu_address:x}')

	mut reference := cpu.new_texture(w, h, .xrgb8888)!
	mut cpu_glyphs := cpu.new_texture(90, 30, .a8)!
	mut cpu_image := cpu.new_texture(48, 36, .xrgb8888)!
	fill_sources(image, glyphs)
	fill_sources(cpu_image, cpu_glyphs)
	mut on_agx := agx.new_command_buffer()
	mut on_cpu := cpu.new_command_buffer()
	draw(mut on_agx, target, glyphs, image)!
	draw(mut on_cpu, reference, cpu_glyphs, cpu_image)!
	check.expect(same(target, reference), 'drawing into GPU memory matches the CPU backend')

	// Freed address ranges are reused by the next buffer of the same size.
	freed := target.gpu_address
	agx.free_texture(mut target)
	mut again := agx.new_texture(w, h, .xrgb8888)!
	check.expect(again.gpu_address == freed, 'a freed GPU range is reused')
	// A large texture: 1920x1080 is 8 MB of GPU memory.
	mut large := agx.new_texture(1920, 1080, .xrgb8888)!
	on_agx.fill(large, large.bounds(), 0x00ff00)
	on_agx.commit()!
	check.expect(unsafe { (&u32(large.row(1079)))[1919] } == 0x00ff00, 'a 1920x1080 GPU texture is drawable')
	agx.free_texture(mut large)
	agx.free_texture(mut again)
	agx.free_texture(mut glyphs)
	agx.free_texture(mut image)
	on_agx.free()
	on_cpu.free()
	agx.close()
}

fn main() {
	mut check := Check{}
	run(mut check) or {
		println('gfx-agx: FAIL ${err.msg()}')
		check.failures++
	}
	println(if check.failures == 0 {
		'GFX AGX CHECK: PASS'
	} else {
		'GFX AGX CHECK: FAIL (${check.failures})'
	})
	if C.getpid() == 1 {
		C.sync()
		// LINUX_REBOOT_CMD_POWER_OFF
		C.reboot(i32(0x4321fedc))
	}
	exit(if check.failures == 0 { 0 } else { 1 })
}
