// SPDX-License-Identifier: GPL-2.0-or-later
// Times each gfx operation over a 2048x1536 frame, the QEMU desktop's size
// at 2x, and reports milliseconds per frame and pixels per second.
//
//	v -prod -enable-globals -gc none -path '@vlib|@vmodules|.' run gfx/tools/bench.v
module main

import gfx
import time

const width = 2048
const height = 1536

fn report(name string, frames int, elapsed time.Duration) {
	ms := f64(elapsed.microseconds()) / 1000.0 / frames
	rate := f64(width) * height * frames / (f64(elapsed.microseconds()) / 1_000_000.0) / 1e9
	println('${name:-26s} ${ms:8.3f} ms/frame ${rate:6.2f} Gpixel/s')
}

fn main() {
	mut device := gfx.open()
	println('device: ${device.info.name}')
	mut frame := device.new_texture(width, height, .xrgb8888)!
	mut other := device.new_texture(width, height, .xrgb8888)!
	mut half := device.new_texture(width / 2, height / 2, .xrgb8888)!
	mut glyphs := device.new_texture(width, height, .a8)!
	for y in 0 .. height {
		for x in 0 .. width {
			unsafe {
				(&u32(other.row(y)))[x] = u32(x * 2654435761 + y)
				(&u8(glyphs.row(y)))[x] = u8(if (x / 3 + y / 5) % 3 == 0 {
					(x * 7) & 0xff
				} else {
					0
				})
			}
		}
	}
	mut cb := device.new_command_buffer()
	whole := frame.bounds()
	frames := 50
	mut sw := time.new_stopwatch()
	for _ in 0 .. frames {
		cb.fill(frame, whole, 0x336699)
		cb.commit()!
	}
	report('fill', frames, sw.elapsed())
	sw.restart()
	for _ in 0 .. frames {
		cb.blend_fill(frame, whole, 0xffffff, 96)
		cb.commit()!
	}
	report('blend_fill', frames, sw.elapsed())
	sw.restart()
	for _ in 0 .. frames {
		cb.copy(other, whole, frame, 0, 0)
		cb.commit()!
	}
	report('copy', frames, sw.elapsed())
	sw.restart()
	for _ in 0 .. frames {
		cb.copy_opaque(other, whole, frame, 0, 0)
		cb.commit()!
	}
	report('copy_opaque', frames, sw.elapsed())
	sw.restart()
	for _ in 0 .. frames {
		cb.scale(half, half.bounds(), frame, whole, .nearest)
		cb.commit()!
	}
	report('scale 2x nearest', frames, sw.elapsed())
	sw.restart()
	for _ in 0 .. frames {
		cb.scale(half, half.bounds(), frame, whole, .bilinear)
		cb.commit()!
	}
	report('scale 2x bilinear', frames, sw.elapsed())
	sw.restart()
	for _ in 0 .. frames {
		cb.mask(glyphs, whole, frame, 0, 0, 0x202020, 255)
		cb.commit()!
	}
	report('mask (text coverage)', frames, sw.elapsed())
	// Many small commands, as a desktop frame is: 32x32 fills.
	sw.restart()
	for _ in 0 .. frames {
		for y := 0; y < height; y += 32 {
			for x := 0; x < width; x += 32 {
				cb.fill(frame, gfx.Rect{x, y, 32, 32}, u32(x ^ y))
			}
		}
		cb.commit()!
	}
	report('fill as 3072 32x32 tiles', frames, sw.elapsed())
	// What recording and running one command costs on its own.
	mut dot := device.new_texture(8, 8, .xrgb8888)!
	calls := 1_000_000
	sw.restart()
	for i in 0 .. calls {
		cb.fill(dot, gfx.Rect{i & 7, 0, 1, 1}, u32(i))
		cb.commit()!
	}
	ns := f64(sw.elapsed().nanoseconds()) / calls
	println('one 1x1 fill and commit    ${ns:8.1f} ns')
	device.free_texture(mut dot)
	device.free_texture(mut frame)
	device.free_texture(mut other)
	device.free_texture(mut half)
	device.free_texture(mut glyphs)
	cb.free()
}
